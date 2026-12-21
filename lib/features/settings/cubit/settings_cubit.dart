import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// SharedPreferences key for the user-selected speech model identifier.
const selectedSpeechModelPrefKey = 'selected_model_id';

/// Mutable holder for the currently active speech recognition model ID.
class SelectedSpeechModel {
  SelectedSpeechModel([this.value]);

  String? value;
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
    this.isWeb = false,
    this.downloadingModelId,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
  });

  final String language;
  final List<SpeechModelOption> models;
  final String selectedModelId;
  final bool isWeb;
  final String? downloadingModelId;
  final int receivedBytes;
  final int totalBytes;
  final Object? error;

  bool get isDownloading => downloadingModelId != null;

  SettingsState copyWith({
    List<SpeechModelOption>? models,
    String? selectedModelId,
    String? downloadingModelId,
    bool clearDownloading = false,
    int? receivedBytes,
    int? totalBytes,
    Object? error,
    bool clearError = false,
  }) {
    return SettingsState(
      language: language,
      models: models ?? this.models,
      selectedModelId: selectedModelId ?? this.selectedModelId,
      isWeb: isWeb,
      downloadingModelId: clearDownloading
          ? null
          : (downloadingModelId ?? this.downloadingModelId),
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

/// Resolves the persisted speech model ID for [language], falling back to the
/// language's default model when none is stored or the stored ID is invalid.
String resolveSelectedSpeechModelId(
  SharedPreferences prefs,
  String language,
) {
  final available = availableSpeechModelsForLanguage(language);
  final stored =
      prefs.getString(selectedSpeechModelPrefKey) ??
      prefs.getString('installed_model_id');
  if (stored != null && available.any((m) => m.id == stored)) {
    return stored;
  }
  return speechModelIdForLanguage(language);
}

/// Manages speech recognition model selection and on-demand downloads.
class SettingsCubit extends Cubit<SettingsState> {
  SettingsCubit({
    required String language,
    required ResourceRepository resources,
    String? initialModelId,
    SharedPreferences? prefs,
    void Function(String modelId)? onModelChanged,
    bool isWeb = kIsWeb,
  }) : _language = language,
       _resources = resources,
       _prefs = prefs,
       _onModelChanged = onModelChanged,
       _isWeb = isWeb,
       super(
         SettingsState(
           language: language,
           isWeb: isWeb,
           models: [
             for (final model in availableSpeechModelsForLanguage(language))
               SpeechModelOption(
                 resource: model,
                 isInstalled: _isModelReady(resources, model.id, isWeb: isWeb),
               ),
           ],
           selectedModelId:
               initialModelId ?? speechModelIdForLanguage(language),
         ),
       );

  final String _language;
  final ResourceRepository _resources;
  final SharedPreferences? _prefs;
  final void Function(String modelId)? _onModelChanged;
  final bool _isWeb;
  StreamSubscription<ResourceState>? _subscription;
  var _canceled = false;

  static bool _isModelReady(
    ResourceRepository resources,
    String modelId, {
    required bool isWeb,
  }) {
    if (isWeb) return true;
    if (!resources.isModelPresent(modelId)) return false;
    final vad = requiredVadModelFor(modelId);
    if (vad != null && !resources.isModelPresent(vad.id)) return false;
    return true;
  }

  Future<SharedPreferences> _resolvePrefs() async =>
      _prefs ?? SharedPreferences.getInstance();

  /// Loads the persisted selection and refreshes installed flags.
  Future<void> load() async {
    final prefs = await _resolvePrefs();
    if (isClosed) return;
    final selectedId = resolveSelectedSpeechModelId(prefs, _language);
    emit(
      state.copyWith(
        models: _buildOptions(),
        selectedModelId: selectedId,
        clearError: true,
      ),
    );
  }

  /// Switches the active speech recognition model to [modelId], downloading
  /// the model (and its companion VAD model, if required) first if absent.
  Future<void> selectModel(String modelId) async {
    if (state.isDownloading) return;
    final model = speechModelById(modelId);
    if (model == null) return;
    if (modelId == state.selectedModelId &&
        _isModelReady(_resources, modelId, isWeb: _isWeb)) {
      return;
    }

    _canceled = false;
    final vadModel = requiredVadModelFor(model.id);

    if (_isModelReady(_resources, model.id, isWeb: _isWeb)) {
      await _persistSelection(model);
      if (isClosed) return;
      emit(
        state.copyWith(
          models: _buildOptions(),
          selectedModelId: model.id,
          clearError: true,
        ),
      );
      _onModelChanged?.call(model.id);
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
      await _persistSelection(model);
      if (isClosed) return;
      emit(
        state.copyWith(
          models: _buildOptions(),
          selectedModelId: model.id,
          clearDownloading: true,
          receivedBytes: 0,
          totalBytes: 0,
          clearError: true,
        ),
      );
      _onModelChanged?.call(model.id);
    } on InstallCanceledException {
      if (!isClosed) {
        emit(
          state.copyWith(
            models: _buildOptions(),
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

  Future<void> _persistSelection(LockedResource model) async {
    final prefs = await _resolvePrefs();
    await prefs.setString(selectedSpeechModelPrefKey, model.id);
    if (!_isWeb) {
      await prefs.setString('installed_model_id', model.id);
      await prefs.setString('installed_model_sha256', model.sha256);
    }
  }

  List<SpeechModelOption> _buildOptions() {
    return [
      for (final model in availableSpeechModelsForLanguage(_language))
        SpeechModelOption(
          resource: model,
          isInstalled: _isModelReady(_resources, model.id, isWeb: _isWeb),
        ),
    ];
  }

  @override
  Future<void> close() async {
    cancelDownload();
    await _subscription?.cancel();
    return super.close();
  }
}
