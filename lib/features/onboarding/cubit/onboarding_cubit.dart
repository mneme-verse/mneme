import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/resources/background_download_service.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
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
  /// The user is choosing one or more corpus languages.
  languageSelection,

  /// Resources are being downloaded and verified.
  installing,

  /// All resources are installed and the selection is persisted.
  completed,

  /// The last install attempt failed or was canceled.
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

/// Typed onboarding state. Byte progress refers to the resource named by
/// [resource].
class OnboardingState {
  const OnboardingState({
    required this.phase,
    this.language,
    this.selectedLanguages = const <String>['ru'],
    this.installedLanguages = const <String>[],
    this.fastStart = false,
    this.fullPackAvailable = true,
    this.deferSpeechModel = true,
    this.corpusPackBytes = const <String, int>{},
    this.catalogPackBytes = const <String, int>{},
    this.resource,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.currentStep = 0,
    this.totalSteps = 0,
    this.error,
  });

  const OnboardingState.languageSelection({
    this.selectedLanguages = const <String>['ru'],
    this.fastStart = false,
    this.fullPackAvailable = true,
    this.deferSpeechModel = true,
    this.corpusPackBytes = const <String, int>{},
    this.catalogPackBytes = const <String, int>{},
  }) : phase = OnboardingPhase.languageSelection,
       language = null,
       installedLanguages = const <String>[],
       resource = null,
       receivedBytes = 0,
       totalBytes = 0,
       currentStep = 0,
       totalSteps = 0,
       error = null;

  final OnboardingPhase phase;
  final String? language;
  final List<String> selectedLanguages;
  final List<String> installedLanguages;
  final bool fastStart;
  final bool fullPackAvailable;
  final bool deferSpeechModel;
  final Map<String, int> corpusPackBytes;
  final Map<String, int> catalogPackBytes;
  final OnboardingResource? resource;
  final int receivedBytes;
  final int totalBytes;
  final int currentStep;
  final int totalSteps;
  final Object? error;

  OnboardingState copyWith({
    OnboardingPhase? phase,
    String? language,
    List<String>? selectedLanguages,
    List<String>? installedLanguages,
    bool? fastStart,
    bool? fullPackAvailable,
    bool? deferSpeechModel,
    Map<String, int>? corpusPackBytes,
    Map<String, int>? catalogPackBytes,
    OnboardingResource? resource,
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
      fastStart: fastStart ?? this.fastStart,
      fullPackAvailable: fullPackAvailable ?? this.fullPackAvailable,
      deferSpeechModel: deferSpeechModel ?? this.deferSpeechModel,
      corpusPackBytes: corpusPackBytes ?? this.corpusPackBytes,
      catalogPackBytes: catalogPackBytes ?? this.catalogPackBytes,
      resource: resource,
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

/// Installs corpus packs and speech models for one or more chosen languages,
/// then persists the selection.
class OnboardingCubit extends Cubit<OnboardingState> {
  OnboardingCubit({
    required this._resources,
    required this._manifestClient,
    LockedResource? speechModel,
    LockedResource? vadModel,
    this._prefs,
    DeviceWakeLock? wakeLock,
    BackgroundDownloadService? backgroundDownloadService,
    List<String>? initialSelectedLanguages,
    this.isWeb = kIsWeb,
  }) : _speechModelOverride = speechModel,
       _vadModel = vadModel ?? sileroVadModel,
       _wakeLock = wakeLock ?? const WakelockPlusDevice(),
       _backgroundDownloadService =
           backgroundDownloadService ??
           const PlatformBackgroundDownloadService(owner: 'onboarding'),
       super(
         OnboardingState.languageSelection(
           selectedLanguages:
               initialSelectedLanguages != null &&
                   initialSelectedLanguages.isNotEmpty
               ? List<String>.unmodifiable(initialSelectedLanguages)
               : const <String>['ru'],
         ),
       );

  final ResourceRepository _resources;
  final CorpusManifestClient _manifestClient;
  final LockedResource? _speechModelOverride;
  final LockedResource _vadModel;
  final SharedPreferences? _prefs;
  final DeviceWakeLock _wakeLock;
  final BackgroundDownloadService _backgroundDownloadService;
  final bool isWeb;
  bool _fastStartTouched = false;
  bool _languagesTouched = false;
  _OnboardingRun? _run;

  static const _notificationTitle = 'Mneme';
  static const _defaultCorpusNotificationText = 'Downloading poem corpus';
  static const _defaultModelNotificationText = 'Downloading speech model';
  static const _notificationThrottle = Duration(milliseconds: 500);

  /// Notification body shown while downloading corpus packs.
  String corpusNotificationText = _defaultCorpusNotificationText;

  /// Notification body shown while downloading speech recognition models.
  String modelNotificationText = _defaultModelNotificationText;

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
    final current = List<String>.from(state.selectedLanguages);
    if (current.contains(language)) {
      current.remove(language);
    } else {
      current.add(language);
    }
    emit(state.copyWith(selectedLanguages: List<String>.unmodifiable(current)));
  }

  /// Toggles Fast Start (install only the lightweight L0 catalog first).
  void toggleFastStart({required bool value}) {
    if (state.phase != OnboardingPhase.languageSelection) return;
    _fastStartTouched = true;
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

  /// Fetches published corpus and catalog pack sizes from `manifest.json` so
  /// upfront estimates reflect the actual release instead of static fallbacks.
  Future<void> loadCorpusSizes() async {
    final prefs = await _resolvePrefs();
    if (!isClosed &&
        state.phase == OnboardingPhase.languageSelection &&
        !_languagesTouched) {
      final restored = resolveSelectedLanguages(
        prefs,
      ).where(onboardingLanguages.contains).toList(growable: false);
      if (restored.isNotEmpty) {
        emit(
          state.copyWith(
            selectedLanguages: List<String>.unmodifiable(restored),
          ),
        );
      }
    }
    try {
      final manifest = await _manifestClient.fetchManifest(retry: false);
      if (isClosed || state.phase != OnboardingPhase.languageSelection) {
        return;
      }
      final sizes = <String, int>{};
      final catalogSizes = <String, int>{};
      for (final entry in manifest.packs.entries) {
        sizes[entry.key] = entry.value.sizeBytes;
        final catalog = entry.value.modules?.catalog;
        if (catalog != null) {
          catalogSizes[entry.key] = catalog.sizeBytes;
        }
      }
      if (sizes.isEmpty && catalogSizes.isEmpty) return;
      final hasAnyFullPack = manifest.packs.values.any((p) => p.hasFullPack);
      emit(
        state.copyWith(
          corpusPackBytes: Map<String, int>.unmodifiable(sizes),
          catalogPackBytes: Map<String, int>.unmodifiable(catalogSizes),
          fullPackAvailable: hasAnyFullPack,
          fastStart:
              !hasAnyFullPack ||
              (!_fastStartTouched && catalogSizes.isNotEmpty) ||
              state.fastStart,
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

  /// Starts installing corpus packs and speech models for [languages].
  Future<void> installLanguages(List<String> languages) async {
    final normalized = <String>[
      for (final lang in languages)
        if (onboardingLanguages.contains(lang)) lang,
    ];
    if (normalized.isEmpty) return;

    final fastStart = state.fastStart;
    final deferSpeechModel = state.deferSpeechModel && !isWeb;
    final primaryLanguage = normalized.first;
    final modelsToInstall = <String, LockedResource>{};
    final perLangModelIds = <String, String>{};

    for (final lang in normalized) {
      final model = _modelFor(lang);
      perLangModelIds[lang] = isWeb ? speechModelIdForLanguage(lang) : model.id;
      if (!deferSpeechModel) {
        modelsToInstall[model.id] = model;
        if (_speechModelOverride == null) {
          final vad = requiredVadModelFor(model.id);
          if (vad != null) {
            modelsToInstall[vad.id] = vad; // coverage:ignore-line
          }
        } else if (model.id == russianSpeechModelId) {
          modelsToInstall[_vadModel.id] = _vadModel;
        }
      }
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
    run.subscription = _resources.states.listen((update) {
      if (!identical(_run, run)) return;
      if (state.phase != OnboardingPhase.installing) return;
      final isModel =
          modelsToInstall.containsKey(update.id) ||
          update.id == sileroVadModel.id;
      final resource = isModel
          ? OnboardingResource.speechModel
          : OnboardingResource.corpus;
      emit(
        state.copyWith(
          resource: resource,
          receivedBytes: update.receivedBytes,
          totalBytes: update.totalBytes,
        ),
      );
      final now = DateTime.now();
      final resourceChanged = lastNotifiedResource != resource;
      final finished =
          update.totalBytes > 0 && update.receivedBytes >= update.totalBytes;
      final elapsed = lastNotificationUpdate == null
          ? _notificationThrottle
          : now.difference(lastNotificationUpdate!);
      if (resourceChanged || finished || elapsed >= _notificationThrottle) {
        lastNotificationUpdate = now;
        lastNotifiedResource = resource;
        unawaited(
          _updateBackgroundProgress(
            resource: resource,
            receivedBytes: update.receivedBytes,
            totalBytes: update.totalBytes,
          ),
        );
      }
    });

    final totalSteps = normalized.length + modelsToInstall.length;
    var currentStep = 0;

    emit(
      OnboardingState(
        phase: OnboardingPhase.installing,
        language: primaryLanguage,
        selectedLanguages: List<String>.unmodifiable(normalized),
        fastStart: fastStart,
        fullPackAvailable: state.fullPackAvailable,
        deferSpeechModel: deferSpeechModel,
        corpusPackBytes: state.corpusPackBytes,
        catalogPackBytes: state.catalogPackBytes,
        resource: OnboardingResource.corpus,
        currentStep: 1,
        totalSteps: totalSteps,
      ),
    );

    try {
      await _backgroundDownloadService.start(
        title: _notificationTitle,
        text: _resourceNotificationText(OnboardingResource.corpus),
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
        final catalog = fastStart ? pack.modules?.catalog : null;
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
      }

      for (final entry in modelsToInstall.values) {
        if (run.token.isCanceled) throw InstallCanceledException(entry.id);
        currentStep++;
        emit(
          state.copyWith(
            resource: OnboardingResource.speechModel,
            receivedBytes: 0,
            totalBytes: entry.sizeBytes,
            currentStep: currentStep,
            totalSteps: totalSteps,
          ),
        );
        await _resources.installSpeechModel(entry);
        if (run.token.isCanceled) throw InstallCanceledException(entry.id);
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
      await prefs.setBool('speech_model_deferred', deferSpeechModel);
      if (!deferSpeechModel) {
        await prefs.setString('installed_model_id', primaryModel.id);
        await prefs.setString('installed_model_sha256', primaryModel.sha256);
      }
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
        emit(state.copyWith(phase: OnboardingPhase.failed));
      }
      rethrow;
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

  /// Cancels the in-flight install.
  void cancel() {
    _run?.token.cancel();
    final langs = state.selectedLanguages.isNotEmpty
        ? state.selectedLanguages
        : [?state.language];
    for (final lang in langs) {
      corpusPackCandidates(lang).forEach(_resources.cancel);
      _resources.cancel(_modelFor(lang).id);
    }
    _resources.cancel(sileroVadModel.id);
  }

  /// Returns to language selection after a failure, preserving current
  /// selection.
  void resetToLanguageSelection() {
    emit(
      OnboardingState.languageSelection(
        selectedLanguages: state.selectedLanguages,
        fastStart: state.fastStart,
        fullPackAvailable: state.fullPackAvailable,
        deferSpeechModel: state.deferSpeechModel,
        corpusPackBytes: state.corpusPackBytes,
        catalogPackBytes: state.catalogPackBytes,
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
    required int receivedBytes,
    required int totalBytes,
  }) async {
    try {
      await _backgroundDownloadService.updateProgress(
        title: _notificationTitle,
        text: _resourceNotificationText(resource),
        receivedBytes: receivedBytes,
        totalBytes: totalBytes,
      );
    } on Object catch (_) {}
  }

  String _resourceNotificationText(OnboardingResource resource) {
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
