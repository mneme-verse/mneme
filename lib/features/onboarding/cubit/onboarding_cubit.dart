import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/wake_lock.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Returns the compressed corpus pack download size in MB for [language],
/// preferring live byte counts from [corpusPackBytes] (loaded from
/// `manifest.json`) and falling back to [fallbackCorpusPackBytes].
int estimatedCorpusPackMbFor(
  String language, {
  Map<String, int> corpusPackBytes = const <String, int>{},
}) {
  final bytes =
      corpusPackBytes[language] ??
      fallbackCorpusPackBytes[language] ??
      defaultFallbackCorpusPackBytes;
  return (bytes / (1024 * 1024)).round();
}

/// Phases of first-run resource installation.
enum OnboardingPhase {
  /// The user is choosing one or more corpus languages and modules.
  languageSelection,

  /// Immediate L0 catalog packs are being downloaded and verified.
  installing,

  /// Catalog packs are installed and selection is persisted.
  completed,

  /// The last install attempt failed.
  failed,
}

/// Which resource is currently being installed.
enum OnboardingResource { corpus, speechModel }

/// Returns default onboarding languages derived from the active UI locale.
///
/// Defaults to Russian when [languageCode] is `null` or starts with `ru`, and
/// English otherwise.
List<String> defaultOnboardingLanguagesForLocale(String? languageCode) {
  if (languageCode == null ||
      languageCode.isEmpty ||
      languageCode.toLowerCase().startsWith('ru')) {
    return const <String>['ru'];
  }
  return const <String>['en'];
}

/// Builds the default per-language hierarchical selection map.
Map<String, LanguageDownloadSelection> buildDefaultOnboardingSelections({
  required List<String> activeLanguages,
  required bool isWeb,
  bool isCellular = false,
}) {
  final result = <String, LanguageDownloadSelection>{};
  for (final lang in onboardingLanguages) {
    final enabled = activeLanguages.contains(lang);
    final autoModules = enabled && !isCellular;
    result[lang] = LanguageDownloadSelection(
      enabled: enabled,
      fts: autoModules,
      semantic: autoModules,
      speechModel: autoModules && !isWeb,
    );
  }
  return Map<String, LanguageDownloadSelection>.unmodifiable(result);
}

/// Typed onboarding state. Byte progress refers to the resource named by
/// [resource].
class OnboardingState {
  const OnboardingState({
    required this.phase,
    this.language,
    this.selectedLanguages = const <String>['ru'],
    this.installedLanguages = const <String>[],
    this.selections = const <String, LanguageDownloadSelection>{},
    this.isCellular = false,
    this.fastStart = true,
    this.fullPackAvailable = true,
    this.deferSpeechModel = true,
    this.corpusPackBytes = const <String, int>{},
    this.catalogPackBytes = const <String, int>{},
    this.ftsPackBytes = const <String, int>{},
    this.vectorPackBytes = const <String, int>{},
    this.embeddingModelBytes,
    this.resource,
    this.resourcePhase = ResourcePhase.downloading,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.currentStep = 0,
    this.totalSteps = 0,
    this.error,
  });

  const OnboardingState.languageSelection({
    this.selectedLanguages = const <String>['ru'],
    this.selections = const <String, LanguageDownloadSelection>{},
    this.isCellular = false,
    this.fastStart = true,
    this.fullPackAvailable = true,
    this.deferSpeechModel = true,
    this.corpusPackBytes = const <String, int>{},
    this.catalogPackBytes = const <String, int>{},
    this.ftsPackBytes = const <String, int>{},
    this.vectorPackBytes = const <String, int>{},
    this.embeddingModelBytes,
  }) : phase = OnboardingPhase.languageSelection,
       language = null,
       installedLanguages = const <String>[],
       resource = null,
       resourcePhase = ResourcePhase.downloading,
       receivedBytes = 0,
       totalBytes = 0,
       currentStep = 0,
       totalSteps = 0,
       error = null;

  final OnboardingPhase phase;
  final String? language;
  final List<String> selectedLanguages;
  final List<String> installedLanguages;
  final Map<String, LanguageDownloadSelection> selections;
  final bool isCellular;
  final bool fastStart;
  final bool fullPackAvailable;
  final bool deferSpeechModel;
  final Map<String, int> corpusPackBytes;
  final Map<String, int> catalogPackBytes;
  final Map<String, int> ftsPackBytes;
  final Map<String, int> vectorPackBytes;
  final int? embeddingModelBytes;
  final OnboardingResource? resource;
  final ResourcePhase resourcePhase;
  final int receivedBytes;
  final int totalBytes;
  final int currentStep;
  final int totalSteps;
  final Object? error;

  LanguageDownloadSelection selectionFor(String lang) =>
      selections[lang] ??
      LanguageDownloadSelection(enabled: selectedLanguages.contains(lang));

  OnboardingState copyWith({
    OnboardingPhase? phase,
    String? language,
    List<String>? selectedLanguages,
    List<String>? installedLanguages,
    Map<String, LanguageDownloadSelection>? selections,
    bool? isCellular,
    bool? fastStart,
    bool? fullPackAvailable,
    bool? deferSpeechModel,
    Map<String, int>? corpusPackBytes,
    Map<String, int>? catalogPackBytes,
    Map<String, int>? ftsPackBytes,
    Map<String, int>? vectorPackBytes,
    int? embeddingModelBytes,
    OnboardingResource? resource,
    ResourcePhase? resourcePhase,
    int? receivedBytes,
    int? totalBytes,
    int? currentStep,
    int? totalSteps,
    Object? error,
  }) {
    return OnboardingState(
      phase: phase ?? this.phase,
      language: language ?? this.language,
      selectedLanguages: selectedLanguages ?? this.selectedLanguages,
      installedLanguages: installedLanguages ?? this.installedLanguages,
      selections: selections ?? this.selections,
      isCellular: isCellular ?? this.isCellular,
      fastStart: fastStart ?? this.fastStart,
      fullPackAvailable: fullPackAvailable ?? this.fullPackAvailable,
      deferSpeechModel: deferSpeechModel ?? this.deferSpeechModel,
      corpusPackBytes: corpusPackBytes ?? this.corpusPackBytes,
      catalogPackBytes: catalogPackBytes ?? this.catalogPackBytes,
      ftsPackBytes: ftsPackBytes ?? this.ftsPackBytes,
      vectorPackBytes: vectorPackBytes ?? this.vectorPackBytes,
      embeddingModelBytes: embeddingModelBytes ?? this.embeddingModelBytes,
      resource: resource,
      resourcePhase: resourcePhase ?? this.resourcePhase,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      currentStep: currentStep ?? this.currentStep,
      totalSteps: totalSteps ?? this.totalSteps,
      error: error,
    );
  }
}

/// Languages offered during onboarding, Russian first.
const onboardingLanguages = ['ru', 'en'];

/// Computes an honest upfront download estimate in megabytes using real
/// locked model byte sizes from `resource_locks.dart` and live or fallback
/// corpus pack sizes.
int estimateOnboardingDownloadMb({
  required List<String> languages,
  bool fastStart = false,
  bool deferSpeechModel = false,
  Map<String, int> corpusPackBytes = const <String, int>{},
  Map<String, int> catalogPackBytes = const <String, int>{},
  bool isWeb = kIsWeb,
}) {
  if (languages.isEmpty) return 0;
  final corpusMb = languages.fold<int>(0, (sum, lang) {
    if (fastStart) {
      final bytes =
          catalogPackBytes[lang] ??
          fallbackCatalogPackBytes[lang] ??
          defaultFallbackCorpusPackBytes;
      return sum + (bytes / (1024 * 1024)).round();
    }
    return sum +
        estimatedCorpusPackMbFor(lang, corpusPackBytes: corpusPackBytes);
  });
  if (isWeb || deferSpeechModel) return corpusMb;

  final modelBytes = <String, int>{};
  for (final lang in languages) {
    final model = speechModelForLanguage(lang);
    modelBytes[model.id] = model.sizeBytes;
    final vad = requiredVadModelFor(model.id);
    if (vad != null) {
      modelBytes[vad.id] = vad.sizeBytes; // coverage:ignore-line
    }
  }
  final totalModelBytes = modelBytes.values.fold<int>(0, (a, b) => a + b);
  return corpusMb + (totalModelBytes / (1024 * 1024)).round();
}

/// Installs lightweight L0 catalog packs for the chosen languages on
/// Onboarding, then persists the selection so optional heavy modules can run
/// in the background via `DownloadManagerCubit`.
class OnboardingCubit extends Cubit<OnboardingState> {
  OnboardingCubit({
    required this._resources,
    required this._manifestClient,
    this._prepareCorpusDatabase,
    LockedResource? speechModel,
    LockedResource? vadModel,
    this._prefs,
    DeviceWakeLock? wakeLock,
    BackgroundDownloadService? backgroundDownloadService,
    NetworkTypeChecker? checkNetwork,
    List<String>? initialSelectedLanguages,
    this.isWeb = kIsWeb,
  }) : _speechModelOverride = speechModel,
       _vadModel = vadModel ?? sileroVadModel,
       _wakeLock = wakeLock ?? const WakelockPlusDevice(),
       _backgroundDownloadService =
           backgroundDownloadService ??
           const PlatformBackgroundDownloadService(owner: 'onboarding'),
       _checkNetwork = checkNetwork ?? defaultNetworkTypeChecker,
       super(
         _buildInitialState(
           initialSelectedLanguages: initialSelectedLanguages,
           isWeb: isWeb,
         ),
       );

  static OnboardingState _buildInitialState({
    required List<String>? initialSelectedLanguages,
    required bool isWeb,
  }) {
    final initial =
        initialSelectedLanguages != null && initialSelectedLanguages.isNotEmpty
        ? List<String>.unmodifiable(initialSelectedLanguages)
        : const <String>['ru'];
    return OnboardingState.languageSelection(
      selectedLanguages: initial,
      selections: buildDefaultOnboardingSelections(
        activeLanguages: initial,
        isWeb: isWeb,
      ),
    );
  }

  final ResourceRepository _resources;
  final CorpusManifestClient _manifestClient;
  final Future<void> Function(String language)? _prepareCorpusDatabase;
  final LockedResource? _speechModelOverride;
  final LockedResource _vadModel;
  final SharedPreferences? _prefs;
  final DeviceWakeLock _wakeLock;
  final BackgroundDownloadService _backgroundDownloadService;
  final NetworkTypeChecker _checkNetwork;
  final bool isWeb;
  bool _selectionsTouched = false;
  bool _languagesTouched = false;
  _OnboardingRun? _run;

  static const _notificationTitle = 'Mneme';
  static const _defaultCorpusNotificationText = 'Downloading poem catalog';
  static const _defaultModelNotificationText = 'Downloading speech model';
  static const _defaultExtractingNotificationText = 'Extracting…';
  static const _notificationThrottle = Duration(milliseconds: 500);

  /// Notification body shown while downloading catalog packs.
  String corpusNotificationText = _defaultCorpusNotificationText;

  /// Notification body shown while downloading speech recognition models.
  String modelNotificationText = _defaultModelNotificationText;

  /// Notification body shown while extracting downloaded corpus archives.
  String extractingNotificationText = _defaultExtractingNotificationText;

  LockedResource _modelFor(String language) =>
      _speechModelOverride ?? speechModelForLanguage(language);

  _OnboardingRun? _wakeOwner;
  _OnboardingRun? _serviceOwner;

  Future<SharedPreferences> _resolvePrefs() async =>
      _prefs ?? SharedPreferences.getInstance();

  Future<void> _uninstallCorpusPackSafe(String id) async {
    try {
      if (_resources.isCorpusPackPresent(id)) {
        await _resources.uninstallCorpusPack(id);
      }
    } on Object catch (_) {}
  }

  /// Toggles [language] in the multi-select list during language selection.
  void toggleLanguage(String language) {
    if (state.phase != OnboardingPhase.languageSelection) return;
    _languagesTouched = true;
    _selectionsTouched = true;
    final current = List<String>.from(state.selectedLanguages);
    final nextSelections = Map<String, LanguageDownloadSelection>.from(
      state.selections,
    );
    if (current.contains(language)) {
      current.remove(language);
      nextSelections[language] = const LanguageDownloadSelection();
    } else {
      current.add(language);
      final autoModules = !state.isCellular;
      nextSelections[language] = LanguageDownloadSelection(
        enabled: true,
        fts: autoModules,
        semantic: autoModules,
        speechModel: autoModules && !isWeb,
      );
    }
    emit(
      state.copyWith(
        selectedLanguages: List<String>.unmodifiable(current),
        selections: Map<String, LanguageDownloadSelection>.unmodifiable(
          nextSelections,
        ),
      ),
    );
  }

  /// Toggles an optional child module inside [language].
  ///
  /// Enabling any child module automatically enables [language].
  void toggleModule(
    String language, {
    bool? fts,
    bool? semantic,
    bool? speechModel,
  }) {
    if (state.phase != OnboardingPhase.languageSelection) return;
    _languagesTouched = true;
    _selectionsTouched = true;
    final existing = state.selectionFor(language);
    final nextSel = existing.copyWith(
      enabled:
          existing.enabled ||
          (fts ?? false) ||
          (semantic ?? false) ||
          (speechModel ?? false),
      fts: fts,
      semantic: semantic,
      speechModel: isWeb ? false : speechModel,
    );
    final nextSelections = Map<String, LanguageDownloadSelection>.from(
      state.selections,
    )..[language] = nextSel;
    final currentLangs = List<String>.from(state.selectedLanguages);
    if (nextSel.enabled && !currentLangs.contains(language)) {
      currentLangs.add(language);
    }
    emit(
      state.copyWith(
        selectedLanguages: List<String>.unmodifiable(currentLangs),
        selections: Map<String, LanguageDownloadSelection>.unmodifiable(
          nextSelections,
        ),
      ),
    );
  }

  /// Toggles Fast Start (install only the lightweight L0 catalog first).
  void toggleFastStart({required bool value}) {
    if (state.phase != OnboardingPhase.languageSelection) return;
    emit(state.copyWith(fastStart: value));
  }

  /// Toggles deferring speech recognition model download until later.
  void toggleDeferSpeechModel({required bool value}) {
    if (state.phase != OnboardingPhase.languageSelection) return;
    emit(state.copyWith(deferSpeechModel: value));
  }

  /// Completes onboarding without downloading any corpus pack or speech model
  /// so the user can import and study their own works immediately.
  Future<void> skipCorpusDownload() async {
    if (state.phase != OnboardingPhase.languageSelection) return;
    final prefs = await _resolvePrefs();
    await prefs.setStringList(selectedLanguagesPrefKey, const <String>[]);
    await prefs.remove('selected_language');
    await prefs.setBool('corpus_skipped', true);
    await prefs.setBool('speech_model_deferred', true);
    await prefs.setBool('onboarding_completed', true);
    if (!isClosed) {
      emit(
        state.copyWith(
          phase: OnboardingPhase.completed,
          installedLanguages: const <String>[],
        ),
      );
    }
  }

  /// Probes connectivity and fetches published module sizes from
  /// `manifest.json` so upfront estimates reflect the actual release while
  /// never jumping from missing fallbacks.
  Future<void> loadCorpusSizes() async {
    final prefs = await _resolvePrefs();
    var activeLangs = state.selectedLanguages;
    if (!isClosed &&
        state.phase == OnboardingPhase.languageSelection &&
        !_languagesTouched) {
      final restored = resolveSelectedLanguages(
        prefs,
      ).where(onboardingLanguages.contains).toList(growable: false);
      if (restored.isNotEmpty) {
        activeLangs = List<String>.unmodifiable(restored);
        emit(
          state.copyWith(
            selectedLanguages: activeLangs,
            selections: buildDefaultOnboardingSelections(
              activeLanguages: activeLangs,
              isWeb: isWeb,
              isCellular: state.isCellular,
            ),
          ),
        );
      }
    }

    if (!isWeb) {
      try {
        final net = await _checkNetwork();
        if (!isClosed &&
            state.phase == OnboardingPhase.languageSelection &&
            net == NetworkConnectionType.cellular) {
          emit(
            state.copyWith(
              isCellular: true,
              selections: _selectionsTouched
                  ? state.selections
                  : buildDefaultOnboardingSelections(
                      activeLanguages: state.selectedLanguages,
                      isWeb: isWeb,
                      isCellular: true,
                    ),
            ),
          );
        }
      } on Object catch (_) {}
    }

    try {
      final manifest = await _manifestClient.fetchManifest(retry: false);
      if (isClosed || state.phase != OnboardingPhase.languageSelection) {
        return;
      }
      final sizes = <String, int>{};
      final catalogSizes = <String, int>{};
      final ftsSizes = <String, int>{};
      final vecSizes = <String, int>{};
      for (final entry in manifest.packs.entries) {
        sizes[entry.key] = entry.value.sizeBytes;
        final modules = entry.value.modules;
        if (modules?.catalog != null) {
          catalogSizes[entry.key] = modules!.catalog!.sizeBytes;
        }
        if (modules?.fts != null) {
          ftsSizes[entry.key] = modules!.fts!.sizeBytes;
        }
        if (modules?.vectors != null) {
          vecSizes[entry.key] = modules!.vectors!.sizeBytes;
        }
      }
      if (sizes.isEmpty &&
          catalogSizes.isEmpty &&
          ftsSizes.isEmpty &&
          vecSizes.isEmpty &&
          manifest.embeddingModel == null) {
        return;
      }
      final hasAnyFullPack = manifest.packs.values.any((p) => p.hasFullPack);
      emit(
        state.copyWith(
          corpusPackBytes: Map<String, int>.unmodifiable(sizes),
          catalogPackBytes: Map<String, int>.unmodifiable(catalogSizes),
          ftsPackBytes: Map<String, int>.unmodifiable(ftsSizes),
          vectorPackBytes: Map<String, int>.unmodifiable(vecSizes),
          embeddingModelBytes: manifest.embeddingModel?.sizeBytes,
          fullPackAvailable: hasAnyFullPack,
          fastStart: !hasAnyFullPack || state.fastStart,
        ),
      );
    } on Object catch (_) {
      // Offline or unreachable manifest: keep per-language fallback sizes.
    }
  }

  /// Starts installing resources for a single [language] (kept for backward
  /// compatibility with existing callers and tests).
  Future<void> selectLanguage(String language) =>
      installLanguages(<String>[language]);

  /// Starts installing L0 catalog packs for [languages]. Selected optional
  /// modules (`fts`, `semantic`, `speechModel`) are handed off to
  /// `DownloadManagerCubit` right after `OnboardingPhase.completed` so the
  /// user enters the app immediately.
  Future<void> installLanguages(List<String> languages) async {
    final normalized = <String>[
      for (final lang in languages)
        if (onboardingLanguages.contains(lang)) lang,
    ];
    if (normalized.isEmpty) return;

    final primaryLanguage = normalized.first;
    final perLangModelIds = <String, String>{};
    for (final lang in normalized) {
      final model = _modelFor(lang);
      perLangModelIds[lang] = isWeb ? speechModelIdForLanguage(lang) : model.id;
    }

    _run?.token.cancel();
    if (_run != null) {
      await _releaseLock();
      _wakeOwner = null;
      await _stopBackgroundService();
      _serviceOwner = null;
    }
    await _run?.subscription?.cancel();

    final primaryModel = _modelFor(primaryLanguage);
    final run = _run = _OnboardingRun(InstallCancelToken());
    DateTime? lastNotificationUpdate;
    OnboardingResource? lastNotifiedResource;
    ResourcePhase? lastNotifiedPhase;
    run.subscription = _resources.states.listen((update) {
      if (!identical(_run, run)) return;
      if (state.phase != OnboardingPhase.installing) return;
      if (update.phase != ResourcePhase.downloading &&
          update.phase != ResourcePhase.extracting &&
          update.phase != ResourcePhase.preparing) {
        return;
      }
      final isModel =
          update.id == primaryModel.id || update.id == sileroVadModel.id;
      final resource = isModel
          ? OnboardingResource.speechModel
          : OnboardingResource.corpus;
      final isPreparing = update.phase == ResourcePhase.preparing;
      final received = isPreparing ? 0 : update.receivedBytes;
      final total = isPreparing ? 0 : update.totalBytes;
      emit(
        state.copyWith(
          resource: resource,
          resourcePhase: update.phase,
          receivedBytes: received,
          totalBytes: total,
        ),
      );
      final now = DateTime.now();
      final resourceChanged = lastNotifiedResource != resource;
      final phaseChanged = lastNotifiedPhase != update.phase;
      final finished = total > 0 && received >= total;
      final elapsed = lastNotificationUpdate == null
          ? _notificationThrottle
          : now.difference(lastNotificationUpdate!);
      if (resourceChanged ||
          phaseChanged ||
          finished ||
          elapsed >= _notificationThrottle) {
        lastNotificationUpdate = now;
        lastNotifiedResource = resource;
        lastNotifiedPhase = update.phase;
        unawaited(
          _updateBackgroundProgress(
            resource: resource,
            resourcePhase: update.phase,
            receivedBytes: received,
            totalBytes: total,
          ),
        );
      }
    });

    final totalSteps = normalized.length;
    var currentStep = 0;

    emit(
      OnboardingState(
        phase: OnboardingPhase.installing,
        language: primaryLanguage,
        selectedLanguages: List<String>.unmodifiable(normalized),
        selections: state.selections,
        isCellular: state.isCellular,
        fullPackAvailable: state.fullPackAvailable,
        corpusPackBytes: state.corpusPackBytes,
        catalogPackBytes: state.catalogPackBytes,
        ftsPackBytes: state.ftsPackBytes,
        vectorPackBytes: state.vectorPackBytes,
        embeddingModelBytes: state.embeddingModelBytes,
        resource: OnboardingResource.corpus,
        currentStep: 1,
        totalSteps: totalSteps,
      ),
    );

    try {
      await _backgroundDownloadService.start(
        title: _notificationTitle,
        text: _resourceNotificationText(
          OnboardingResource.corpus,
          ResourcePhase.downloading,
        ),
      );
      if (!run.token.isCanceled && identical(_run, run)) {
        _serviceOwner = run;
      } else if (_serviceOwner == null) {
        await _stopBackgroundService();
      }
    } on Object catch (_) {}

    try {
      await _wakeLock.acquire();
      if (!run.token.isCanceled && identical(_run, run)) {
        _wakeOwner = run;
      } else if (_wakeOwner == null) {
        await _releaseLock();
      }
    } on Object catch (_) {}

    try {
      String? lastCorpusVersion;
      for (final lang in normalized) {
        final pack = await _manifestClient.packFor(lang);
        final catalog = pack.modules?.catalog;
        final targetFile = catalog?.file ?? pack.file;
        final targetUrl = catalog != null
            ? _manifestClient.resourceUrl(catalog.file)
            : _manifestClient.packUrl(pack);
        final targetSha = catalog?.sha256 ?? pack.sha256;
        final targetSize = catalog?.sizeBytes ?? pack.sizeBytes;
        if (run.token.isCanceled) throw InstallCanceledException(targetFile);
        currentStep++;
        lastCorpusVersion = pack.version;
        emit(
          state.copyWith(
            language: lang,
            resource: OnboardingResource.corpus,
            resourcePhase: ResourcePhase.downloading,
            receivedBytes: 0,
            totalBytes: targetSize,
            currentStep: currentStep,
            totalSteps: totalSteps,
          ),
        );
        await _resources.installCorpusPack(
          targetFile,
          targetUrl.toString(),
          targetSha,
          sizeBytes: targetSize,
          fallbackUrl: _manifestClient
              .fallbackResourceUrl(targetFile)
              ?.toString(),
        );
        if (run.token.isCanceled) throw InstallCanceledException(targetFile);
        for (final otherId in corpusPackCandidates(lang)) {
          if (otherId != targetFile) {
            await _uninstallCorpusPackSafe(otherId);
          }
        }
        await _prepareCorpusDatabase?.call(lang);
        if (run.token.isCanceled) throw InstallCanceledException(targetFile);
      }

      final prefs = await _resolvePrefs();
      await prefs.setStringList(selectedLanguagesPrefKey, normalized);
      await prefs.setString('selected_language', primaryLanguage);
      if (lastCorpusVersion != null) {
        await prefs.setString('installed_corpus_version', lastCorpusVersion);
        for (final lang in normalized) {
          await prefs.setString(
            installedCorpusVersionPrefKeyForLanguage(lang),
            lastCorpusVersion,
          );
        }
      }
      // Speech model is deferred until DownloadManager finishes (or on demand).
      await prefs.setBool('speech_model_deferred', true);
      await prefs.setString(
        selectedSpeechModelPrefKey,
        perLangModelIds[primaryLanguage] ?? primaryModel.id,
      );
      for (final entry in perLangModelIds.entries) {
        await prefs.setString(
          selectedSpeechModelPrefKeyForLanguage(entry.key),
          entry.value,
        );
      }
      await prefs.setBool('onboarding_completed', true);

      emit(
        state.copyWith(
          phase: OnboardingPhase.completed,
          language: primaryLanguage,
          installedLanguages: List<String>.unmodifiable(normalized),
        ),
      );
    } on InstallCanceledException {
      if (identical(_run, run)) {
        emit(
          OnboardingState.languageSelection(
            selectedLanguages: state.selectedLanguages,
            selections: state.selections,
            isCellular: state.isCellular,
            corpusPackBytes: state.corpusPackBytes,
            catalogPackBytes: state.catalogPackBytes,
            ftsPackBytes: state.ftsPackBytes,
            vectorPackBytes: state.vectorPackBytes,
            embeddingModelBytes: state.embeddingModelBytes,
          ),
        );
      }
    } catch (error) {
      if (identical(_run, run)) {
        emit(state.copyWith(phase: OnboardingPhase.failed, error: error));
      }
      rethrow;
    } finally {
      if (identical(_run, run)) {
        await run.subscription?.cancel();
        _run = null;
        if (_wakeOwner == run) {
          await _releaseLock();
          _wakeOwner = null;
        }
        if (_serviceOwner == run) {
          await _stopBackgroundService();
          _serviceOwner = null;
        }
      }
    }
  }

  /// Cancels the in-flight catalog install and returns cleanly to language
  /// selection preserving current choices.
  void cancel() {
    _run?.token.cancel();
    final langs = state.selectedLanguages.isNotEmpty
        ? state.selectedLanguages
        : [?state.language];
    for (final lang in langs) {
      corpusPackCandidates(lang).forEach(_resources.cancel);
      _resources.cancel(_modelFor(lang).id);
    }
    _resources.cancel(_vadModel.id);
    if (state.phase == OnboardingPhase.installing) {
      emit(
        OnboardingState.languageSelection(
          selectedLanguages: state.selectedLanguages,
          selections: state.selections,
          isCellular: state.isCellular,
          corpusPackBytes: state.corpusPackBytes,
          catalogPackBytes: state.catalogPackBytes,
          ftsPackBytes: state.ftsPackBytes,
          vectorPackBytes: state.vectorPackBytes,
          embeddingModelBytes: state.embeddingModelBytes,
        ),
      );
    }
  }

  /// Returns to language selection after a failure, preserving current
  /// selection.
  void resetToLanguageSelection() {
    emit(
      OnboardingState.languageSelection(
        selectedLanguages: state.selectedLanguages,
        selections: state.selections,
        isCellular: state.isCellular,
        fastStart: state.fastStart,
        fullPackAvailable: state.fullPackAvailable,
        deferSpeechModel: state.deferSpeechModel,
        corpusPackBytes: state.corpusPackBytes,
        catalogPackBytes: state.catalogPackBytes,
        ftsPackBytes: state.ftsPackBytes,
        vectorPackBytes: state.vectorPackBytes,
        embeddingModelBytes: state.embeddingModelBytes,
      ),
    );
  }

  @override
  Future<void> close() async {
    final run = _run;
    _run = null;
    _wakeOwner = null;
    _serviceOwner = null;
    run?.token.cancel();
    await run?.subscription?.cancel();
    await _releaseLock();
    await _stopBackgroundService();
    return super.close();
  }

  Future<void> _releaseLock() async {
    try {
      await _wakeLock.release();
    } on Object catch (_) {}
  }

  Future<void> _stopBackgroundService() async {
    try {
      await _backgroundDownloadService.stop();
    } on Object catch (_) {}
  }

  Future<void> _updateBackgroundProgress({
    required OnboardingResource resource,
    required ResourcePhase resourcePhase,
    required int receivedBytes,
    required int totalBytes,
  }) async {
    try {
      await _backgroundDownloadService.updateProgress(
        title: _notificationTitle,
        text: _resourceNotificationText(resource, resourcePhase),
        receivedBytes: receivedBytes,
        totalBytes: totalBytes,
      );
    } on Object catch (_) {}
  }

  String _resourceNotificationText(
    OnboardingResource resource,
    ResourcePhase resourcePhase,
  ) {
    if (resourcePhase == ResourcePhase.extracting ||
        resourcePhase == ResourcePhase.preparing) {
      return extractingNotificationText;
    }
    return resource == OnboardingResource.speechModel
        ? modelNotificationText
        : corpusNotificationText;
  }
}

class _OnboardingRun {
  _OnboardingRun(this.token);

  final InstallCancelToken token;
  // ignore: cancel_subscriptions -- canceled on replace, settle, and close.
  StreamSubscription<ResourceState>? subscription;
}
