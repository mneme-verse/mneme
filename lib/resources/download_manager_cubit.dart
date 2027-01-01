import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:flutter/foundation.dart' show immutable, kIsWeb;
import 'package:mneme/features/settings/cubit/settings_cubit.dart'
    show selectedSpeechModelPrefKey, selectedSpeechModelPrefKeyForLanguage;
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Kind of heavy downloadable resource managed by [DownloadManagerCubit].
enum DownloadTaskKind {
  /// L0 catalog pack for a corpus language (`<lang>.catalog.db.gz`).
  languageCatalog,

  /// L2 full-text search index (`<lang>.fts.db.gz`).
  fts,

  /// L3 shared embedding model + L4 language vector index.
  semantic,

  /// Offline speech recognition model (+ companion VAD when required).
  speechModel,

  /// Batch download of all poem shards for an author.
  authorPoems,
}

/// Queue priority order (lower [index] runs first).
enum DownloadPriority {
  /// Explicit foreground request (e.g. user tapped microphone right now).
  /// Urgent tasks start immediately alongside at most one background slot so
  /// they never wait behind a large background transfer.
  urgent,

  /// Full-text search index (enables line/quote search & free recitation).
  fts,

  /// Semantic search (embedding model + vector index).
  semantic,

  /// Offline speech recognition model (+ companion VAD).
  speechModel,

  /// Author poem shard batch download.
  authorPoems,
}

/// Lifecycle status of a single [DownloadTask].
enum DownloadTaskStatus {
  /// Waiting in the background sequential queue.
  queued,

  /// Actively transferring bytes / shards.
  downloading,

  /// Decompressing a verified archive on disk / in browser storage.
  extracting,

  /// Finalizing the extracted database (carry-over, rename, OPFS write).
  preparing,

  /// Finished successfully.
  completed,

  /// Failed with an error (kept in sheet until retried or dismissed).
  failed,
}

/// Per-language selection shared by Onboarding and [DownloadManagerCubit].
@immutable
class LanguageDownloadSelection {
  const LanguageDownloadSelection({
    this.enabled = false,
    this.fts = false,
    this.semantic = false,
    this.speechModel = false,
  });

  final bool enabled;
  final bool fts;
  final bool semantic;
  final bool speechModel;

  LanguageDownloadSelection copyWith({
    bool? enabled,
    bool? fts,
    bool? semantic,
    bool? speechModel,
  }) {
    return LanguageDownloadSelection(
      enabled: enabled ?? this.enabled,
      fts: fts ?? this.fts,
      semantic: semantic ?? this.semantic,
      speechModel: speechModel ?? this.speechModel,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LanguageDownloadSelection &&
          other.enabled == enabled &&
          other.fts == fts &&
          other.semantic == semantic &&
          other.speechModel == speechModel;

  @override
  int get hashCode => Object.hash(enabled, fts, semantic, speechModel);
}

/// Immutable snapshot of a managed download task.
class DownloadTask {
  const DownloadTask({
    required this.id,
    required this.kind,
    required this.language,
    required this.status,
    required this.priority,
    required this.createdAt,
    this.resourceIds = const <String>[],
    this.modelId,
    this.authorName,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.completedCount = 0,
    this.totalCount = 0,
    this.error,
    this.notifyOnComplete = true,
  });

  final String id;
  final DownloadTaskKind kind;
  final String language;
  final List<String> resourceIds;
  final String? modelId;
  final String? authorName;
  final DownloadTaskStatus status;
  final DownloadPriority priority;
  final int receivedBytes;
  final int totalBytes;
  final int completedCount;
  final int totalCount;
  final Object? error;
  final DateTime createdAt;

  /// Whether global SnackBar notification should fire on completion.
  final bool notifyOnComplete;

  bool get isBusyPhase => isDownloading || isExtracting || isPreparing;

  bool get isActive => isBusyPhase || isQueued;

  bool get isDownloading => status == DownloadTaskStatus.downloading;

  bool get isExtracting => status == DownloadTaskStatus.extracting;

  bool get isPreparing => status == DownloadTaskStatus.preparing;

  bool get isQueued => status == DownloadTaskStatus.queued;

  bool get isFailed => status == DownloadTaskStatus.failed;

  /// Normalized progress in `0.0..1.0`, or `null` when indeterminate.
  double? get progress {
    if (isPreparing) return null;
    if (isExtracting) {
      return totalBytes > 0
          ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
          : null;
    }
    if (totalCount > 0 && kind == DownloadTaskKind.authorPoems) {
      return (completedCount / totalCount).clamp(0.0, 1.0);
    }
    if (totalBytes > 0 && receivedBytes > 0) {
      return (receivedBytes / totalBytes).clamp(0.0, 1.0);
    }
    return null;
  }

  DownloadTask copyWith({
    List<String>? resourceIds,
    DownloadTaskStatus? status,
    DownloadPriority? priority,
    int? receivedBytes,
    int? totalBytes,
    int? completedCount,
    int? totalCount,
    Object? error,
    bool clearError = false,
    bool? notifyOnComplete,
  }) {
    return DownloadTask(
      id: id,
      kind: kind,
      language: language,
      resourceIds: resourceIds ?? this.resourceIds,
      modelId: modelId,
      authorName: authorName,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      completedCount: completedCount ?? this.completedCount,
      totalCount: totalCount ?? this.totalCount,
      error: clearError ? null : (error ?? this.error),
      createdAt: createdAt,
      notifyOnComplete: notifyOnComplete ?? this.notifyOnComplete,
    );
  }
}

/// Broadcast notification emitted when a managed download settles.
class DownloadCompletionEvent {
  const DownloadCompletionEvent({
    required this.taskId,
    required this.kind,
    required this.language,
    required this.succeeded,
    this.modelId,
    this.authorName,
    this.error,
    this.canceled = false,
    this.notifyUser = true,
  });

  final String taskId;
  final DownloadTaskKind kind;
  final String language;
  final String? modelId;
  final String? authorName;
  final bool succeeded;
  final Object? error;
  final bool canceled;
  final bool notifyUser;
}

/// Global state exposed by [DownloadManagerCubit].
class DownloadManagerState {
  const DownloadManagerState({
    this.tasks = const <String, DownloadTask>{},
  });

  final Map<String, DownloadTask> tasks;

  DownloadTask? taskFor(String id) => tasks[id];

  /// Active tasks sorted with running tasks first, then priority, then FIFO.
  List<DownloadTask> get activeTasks {
    final list = tasks.values.where((t) => t.isActive).toList()
      ..sort((a, b) {
        if (a.isBusyPhase != b.isBusyPhase) {
          return a.isBusyPhase ? -1 : 1;
        }
        final prio = a.priority.index.compareTo(b.priority.index);
        if (prio != 0) return prio;
        return a.createdAt.compareTo(b.createdAt);
      });
    return list;
  }

  List<DownloadTask> get failedTasks =>
      tasks.values.where((t) => t.isFailed).toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  bool get hasActiveDownloads => tasks.values.any((t) => t.isActive);

  bool get hasExtractingTasks =>
      tasks.values.any((t) => t.isExtracting || t.isPreparing);

  bool get hasFailedDownloads => tasks.values.any((t) => t.isFailed);

  bool get hasVisibleTasks => hasActiveDownloads || hasFailedDownloads;

  /// Aggregate progress across active tasks with known byte/count totals.
  double? get aggregateProgress {
    final active = tasks.values.where((t) => t.isActive).toList();
    if (active.isEmpty) return null;
    if (active.any((t) => t.isPreparing) &&
        !active.any((t) => t.isDownloading || t.isExtracting)) {
      return null;
    }
    var byteTotal = 0;
    var byteReceived = 0;
    for (final task in active) {
      if (task.isPreparing) continue;
      if (task.totalBytes > 0) {
        byteTotal += task.totalBytes;
        byteReceived += task.receivedBytes.clamp(0, task.totalBytes);
      } else if (task.totalCount > 0) {
        final fraction = (task.completedCount / task.totalCount).clamp(
          0.0,
          1.0,
        );
        byteTotal += 100;
        byteReceived += (fraction * 100).round();
      }
    }
    if (byteTotal <= 0) return null;
    return (byteReceived / byteTotal).clamp(0.0, 1.0);
  }
}

/// App-scoped download manager that keeps heavy downloads alive across route
/// navigation, enforces smart priority ordering, deduplicates requests, and
/// emits live progress & completion events.
class DownloadManagerCubit extends Cubit<DownloadManagerState> {
  DownloadManagerCubit({
    required this.resources,
    required this.manifestClient,
    this.onFtsInstalled,
    this.onSemanticInstalled,
    this.onSpeechModelInstalled,
    this.semanticSearch,
    this.resolvePrefs,
    this.isWeb = kIsWeb,
  }) : super(const DownloadManagerState());

  final ResourceRepository resources;
  final CorpusManifestClient manifestClient;
  final Future<void> Function(String language)? onFtsInstalled;
  final Future<void> Function(String language)? onSemanticInstalled;
  final void Function(String modelId, {String? language})?
  onSpeechModelInstalled;
  final SemanticSearchService? semanticSearch;
  final Future<SharedPreferences> Function()? resolvePrefs;
  final bool isWeb;

  static String catalogTaskId(String language) => 'catalog:$language';
  static String ftsTaskId(String language) => '$language.fts.db.gz';
  static String semanticTaskId(String language) => 'semantic:$language';
  static String speechModelTaskId(String modelId) => 'speech:$modelId';
  static String authorTaskId(String authorName, {String? language}) =>
      'author:${language ?? 'all'}:$authorName';

  final _entries = <String, _ManagedEntry>{};
  final _eventsController =
      StreamController<DownloadCompletionEvent>.broadcast();
  final _foregroundWaiters = <String, int>{};
  _ManagedEntry? _activeBackgroundEntry;
  bool _pumping = false;
  int _seq = 0;

  /// Broadcast stream of completion/failure/cancellation events.
  Stream<DownloadCompletionEvent> get events => _eventsController.stream;

  /// Marks a task as currently awaited in the foreground (suppresses redundant
  /// completion SnackBar while the caller is visibly showing progress).
  void setForegroundWaiting(String taskId, {required bool waiting}) {
    final current = _foregroundWaiters[taskId] ?? 0;
    if (waiting) {
      _foregroundWaiters[taskId] = current + 1;
    } else if (current <= 1) {
      _foregroundWaiters.remove(taskId);
    } else {
      _foregroundWaiters[taskId] = current - 1;
    }
  }

  /// Enqueues an L2 FTS index download for [language].
  Future<bool> enqueueFts(
    String language, {
    DownloadPriority priority = DownloadPriority.fts,
    bool notifyOnComplete = true,
  }) {
    final taskId = ftsTaskId(language);
    final initialTotal =
        fallbackFtsPackBytes[language] ?? defaultFallbackCorpusPackBytes;
    return _enqueue(
      id: taskId,
      kind: DownloadTaskKind.fts,
      language: language,
      priority: priority,
      initialResourceIds: ftsPackCandidates(language),
      initialTotalBytes: initialTotal,
      notifyOnComplete: notifyOnComplete,
      runner: (entry) => _runFts(entry, language),
    );
  }

  /// Enqueues semantic search (shared embedding model if absent + vector index)
  /// for [language].
  Future<bool> enqueueSemantic(
    String language, {
    DownloadPriority priority = DownloadPriority.semantic,
    bool notifyOnComplete = true,
  }) {
    final taskId = semanticTaskId(language);
    final embInstalled = resources.isModulePresent(
      defaultEmbeddingModelId,
      isModel: true,
    );
    final initialTotal =
        (embInstalled ? 0 : fallbackEmbeddingModelBytes) +
        (fallbackVectorPackBytes[language] ?? 0);
    return _enqueue(
      id: taskId,
      kind: DownloadTaskKind.semantic,
      language: language,
      priority: priority,
      initialResourceIds: [
        if (!embInstalled) defaultEmbeddingModelId,
        vectorIndexFileFor(language),
      ],
      initialTotalBytes: initialTotal,
      notifyOnComplete: notifyOnComplete,
      runner: (entry) => _runSemantic(entry, language),
    );
  }

  /// Enqueues an offline speech model (+ companion VAD when required).
  Future<bool> enqueueSpeechModel({
    required String language,
    required String modelId,
    DownloadPriority priority = DownloadPriority.speechModel,
    bool notifyOnComplete = true,
    bool persistSelection = true,
  }) {
    final model = speechModelById(modelId);
    if (model == null || isWeb) return Future<bool>.value(false);
    final vad = requiredVadModelFor(model.id);
    final missing = <LockedResource>[
      if (!resources.isModelPresent(model.id)) model,
      // coverage:ignore-start
      if (vad != null && !resources.isModelPresent(vad.id)) vad,
      // coverage:ignore-end
    ];
    if (missing.isEmpty) {
      if (persistSelection) {
        unawaited(_persistSpeechSelection(language, model));
        onSpeechModelInstalled?.call(model.id, language: language);
      }
      return Future<bool>.value(true);
    }
    final totalBytes = missing.fold<int>(0, (sum, r) => sum + r.sizeBytes);
    final taskId = speechModelTaskId(model.id);
    return _enqueue(
      id: taskId,
      kind: DownloadTaskKind.speechModel,
      language: language,
      modelId: model.id,
      priority: priority,
      initialResourceIds: [for (final r in missing) r.id],
      initialTotalBytes: totalBytes,
      notifyOnComplete: notifyOnComplete,
      runner: (entry) => _runSpeechModel(
        entry,
        language: language,
        model: model,
        persistSelection: persistSelection,
      ),
    );
  }

  /// Enqueues a language catalog install (delegated through
  /// [onToggleLanguage]).
  Future<bool> enqueueLanguageCatalog(
    String language, {
    required Future<void> Function(String lang, {required bool enabled})
    onToggleLanguage,
    DownloadPriority priority = DownloadPriority.urgent,
    bool notifyOnComplete = false,
  }) {
    final taskId = catalogTaskId(language);
    final initialTotal =
        fallbackCatalogPackBytes[language] ?? defaultFallbackCorpusPackBytes;
    return _enqueue(
      id: taskId,
      kind: DownloadTaskKind.languageCatalog,
      language: language,
      priority: priority,
      initialResourceIds: corpusPackCandidates(language),
      initialTotalBytes: initialTotal,
      notifyOnComplete: notifyOnComplete,
      runner: (entry) => _runLanguageCatalog(entry, language, onToggleLanguage),
    );
  }

  /// Enqueues an author offline poem shard batch download.
  Future<bool> enqueueAuthorPoems({
    required String authorName,
    required PoetryRepository poetry,
    String? language,
    List<String>? languages,
    DownloadPriority priority = DownloadPriority.authorPoems,
    bool notifyOnComplete = true,
  }) {
    final taskId = authorTaskId(authorName, language: language);
    return _enqueue(
      id: taskId,
      kind: DownloadTaskKind.authorPoems,
      language: language ?? (languages?.firstOrNull ?? ''),
      authorName: authorName,
      priority: priority,
      initialResourceIds: const <String>[],
      initialTotalBytes: 0,
      notifyOnComplete: notifyOnComplete,
      runner: (entry) => _runAuthorPoems(
        entry,
        authorName: authorName,
        poetry: poetry,
        language: language,
        languages: languages,
      ),
    );
  }

  /// Queues all optional modules selected on Onboarding in priority order:
  /// FTS -> Semantic -> Speech Model (deduplicated across languages).
  void enqueueOnboardingModules(
    Map<String, LanguageDownloadSelection> selections, {
    required bool isWeb,
  }) {
    for (final entry in selections.entries) {
      if (!entry.value.enabled) continue;
      if (entry.value.fts &&
          !ftsPackCandidates(entry.key).any(resources.isModulePresent) &&
          !fullPackCandidates(entry.key).any(resources.isModulePresent)) {
        unawaited(enqueueFts(entry.key));
      }
    }
    for (final entry in selections.entries) {
      if (!entry.value.enabled) continue;
      if (entry.value.semantic) {
        unawaited(enqueueSemantic(entry.key));
      }
    }
    if (!isWeb) {
      final seenModels = <String>{};
      for (final entry in selections.entries) {
        if (!entry.value.enabled || !entry.value.speechModel) continue;
        final model = speechModelForLanguage(entry.key);
        if (seenModels.add(model.id)) {
          unawaited(
            enqueueSpeechModel(
              language: entry.key,
              modelId: model.id,
            ),
          );
        }
      }
    }
  }

  /// Explicitly cancels [taskId], aborting its underlying resource transfers.
  void cancelTask(String taskId) {
    final entry = _entries[taskId];
    if (entry == null) return;
    if (entry.canceled) return;
    entry.canceled = true;
    for (final resourceId in entry.resourceIds) {
      if (!_isResourceNeededByOtherActive(resourceId, taskId)) {
        resources.cancel(resourceId);
      }
    }
    unawaited(entry.subscription?.cancel());
    entry.subscription = null;
    if (!entry.completer.isCompleted) {
      entry.completer.complete(false);
    }
    if (identical(_activeBackgroundEntry, entry)) {
      _activeBackgroundEntry = null;
    }
    _entries.remove(taskId);
    final nextTasks = Map<String, DownloadTask>.from(state.tasks)
      ..remove(taskId);
    if (!isClosed) {
      emit(DownloadManagerState(tasks: nextTasks));
    }
    if (!_eventsController.isClosed) {
      _eventsController.add(
        DownloadCompletionEvent(
          taskId: taskId,
          kind: entry.task.kind,
          language: entry.task.language,
          modelId: entry.task.modelId,
          authorName: entry.task.authorName,
          succeeded: false,
          canceled: true,
          notifyUser: false,
        ),
      );
    }
    _pumpQueue();
  }

  /// Re-enqueues a failed task using its original runner descriptor.
  Future<bool> retryTask(String taskId) {
    final entry = _entries[taskId];
    final current = state.tasks[taskId];
    if (entry == null || current == null) return Future<bool>.value(false);
    if (current.isActive) return entry.completer.future;
    return _enqueue(
      id: current.id,
      kind: current.kind,
      language: current.language,
      modelId: current.modelId,
      authorName: current.authorName,
      priority: current.priority,
      initialResourceIds: current.resourceIds,
      initialTotalBytes: current.totalBytes,
      notifyOnComplete: current.notifyOnComplete,
      runner: entry.runner,
    );
  }

  /// Dismisses a single failed/completed entry from the downloads sheet.
  void dismissTask(String taskId) {
    final task = state.tasks[taskId];
    if (task == null || task.isActive) return;
    _entries.remove(taskId);
    final next = Map<String, DownloadTask>.from(state.tasks)..remove(taskId);
    if (!isClosed) emit(DownloadManagerState(tasks: next));
  }

  /// Removes all non-active (failed/completed) entries from the sheet.
  void clearFinished() {
    final next = <String, DownloadTask>{};
    for (final e in state.tasks.entries) {
      if (e.value.isActive) {
        next[e.key] = e.value;
      } else {
        _entries.remove(e.key);
      }
    }
    if (!isClosed) emit(DownloadManagerState(tasks: next));
  }

  bool _isResourceNeededByOtherActive(String resourceId, String excludedTask) {
    for (final e in _entries.entries) {
      if (e.key == excludedTask || e.value.canceled) continue;
      final t = state.tasks[e.key];
      if (t != null && t.isActive && e.value.resourceIds.contains(resourceId)) {
        return true;
      }
    }
    return false;
  }

  Future<bool> _enqueue({
    required String id,
    required DownloadTaskKind kind,
    required String language,
    required DownloadPriority priority,
    required List<String> initialResourceIds,
    required int initialTotalBytes,
    required bool notifyOnComplete,
    required Future<void> Function(_ManagedEntry entry) runner,
    String? modelId,
    String? authorName,
  }) {
    final existing = _entries[id];
    final existingTask = state.tasks[id];
    if (existing != null && existingTask != null && existingTask.isActive) {
      if (priority.index < existingTask.priority.index) {
        final upgraded = existingTask.copyWith(priority: priority);
        _putTask(upgraded);
        existing.task = upgraded;
        if (priority == DownloadPriority.urgent &&
            existingTask.isQueued &&
            !existing.started) {
          unawaited(_startEntry(existing, isBackgroundSlot: false));
        }
      }
      return existing.completer.future;
    }

    final createdAt = DateTime.fromMicrosecondsSinceEpoch(
      DateTime.now().microsecondsSinceEpoch + (_seq++),
    );
    final task = DownloadTask(
      id: id,
      kind: kind,
      language: language,
      modelId: modelId,
      authorName: authorName,
      resourceIds: initialResourceIds,
      status: DownloadTaskStatus.queued,
      priority: priority,
      totalBytes: initialTotalBytes,
      createdAt: createdAt,
      notifyOnComplete: notifyOnComplete,
    );
    final entry = _ManagedEntry(
      task: task,
      resourceIds: List<String>.from(initialResourceIds),
      runner: runner,
    );
    _entries[id] = entry;
    _putTask(task);

    if (priority == DownloadPriority.urgent) {
      unawaited(_startEntry(entry, isBackgroundSlot: false));
    } else {
      _pumpQueue();
    }
    return entry.completer.future;
  }

  void _pumpQueue() {
    if (_pumping || isClosed || _activeBackgroundEntry != null) return;
    _pumping = true;
    try {
      final queued = state.activeTasks
          .where((t) => t.isQueued && t.priority != DownloadPriority.urgent)
          .toList();
      if (queued.isEmpty) return;
      final nextTask = queued.first;
      final entry = _entries[nextTask.id];
      if (entry == null || entry.canceled || entry.started) return;
      _activeBackgroundEntry = entry;
      unawaited(_startEntry(entry, isBackgroundSlot: true));
    } finally {
      _pumping = false;
    }
  }

  Future<void> _startEntry(
    _ManagedEntry entry, {
    required bool isBackgroundSlot,
  }) async {
    if (entry.started || entry.canceled || isClosed) return;
    entry.started = true;
    final running = entry.task.copyWith(
      status: DownloadTaskStatus.downloading,
      clearError: true,
    );
    entry.task = running;
    _putTask(running);

    Object? failure;
    var canceled = false;
    try {
      await entry.runner(entry);
      if (entry.canceled) {
        canceled = true;
      }
    } on InstallCanceledException {
      canceled = true;
    } on Object catch (error) {
      if (entry.canceled) {
        canceled = true;
      } else {
        failure = error;
      }
    } finally {
      await entry.subscription?.cancel();
      entry.subscription = null;
      if (isBackgroundSlot && identical(_activeBackgroundEntry, entry)) {
        _activeBackgroundEntry = null;
      }
    }

    if (canceled) {
      if (!entry.completer.isCompleted) entry.completer.complete(false);
      _pumpQueue();
      return;
    }

    final shouldNotify =
        entry.task.notifyOnComplete &&
        (_foregroundWaiters[entry.task.id] ?? 0) == 0;

    if (failure != null) {
      final failed = entry.task.copyWith(
        status: DownloadTaskStatus.failed,
        error: failure,
      );
      entry.task = failed;
      _putTask(failed);
      if (!entry.completer.isCompleted) entry.completer.complete(false);
      if (!_eventsController.isClosed) {
        _eventsController.add(
          DownloadCompletionEvent(
            taskId: entry.task.id,
            kind: entry.task.kind,
            language: entry.task.language,
            modelId: entry.task.modelId,
            authorName: entry.task.authorName,
            succeeded: false,
            error: failure,
            notifyUser: false,
          ),
        );
      }
    } else {
      _entries.remove(entry.task.id);
      final next = Map<String, DownloadTask>.from(state.tasks)
        ..remove(entry.task.id);
      if (!isClosed) emit(DownloadManagerState(tasks: next));
      if (!entry.completer.isCompleted) entry.completer.complete(true);
      if (!_eventsController.isClosed) {
        _eventsController.add(
          DownloadCompletionEvent(
            taskId: entry.task.id,
            kind: entry.task.kind,
            language: entry.task.language,
            modelId: entry.task.modelId,
            authorName: entry.task.authorName,
            succeeded: true,
            notifyUser: shouldNotify && !entry.skipped,
          ),
        );
      }
    }
    _pumpQueue();
  }

  Future<void> _runFts(_ManagedEntry entry, String language) async {
    final manifest = await manifestClient.fetchManifestPreferCache(
      retry: false,
    );
    if (entry.canceled) throw InstallCanceledException(entry.task.id);
    final info = manifest.packs[language]?.modules?.fts;
    if (info == null) {
      entry.skipped = true;
      return;
    }
    await _runResourceBatch(
      entry,
      items: [
        (
          id: info.file,
          sha256: info.sha256,
          sizeBytes: info.sizeBytes,
          isModel: false,
        ),
      ],
    );
    if (entry.canceled) throw InstallCanceledException(entry.task.id);
    await onFtsInstalled?.call(language);
  }

  Future<void> _runSemantic(_ManagedEntry entry, String language) async {
    final manifest = await manifestClient.fetchManifestPreferCache(
      retry: false,
    );
    if (entry.canceled) throw InstallCanceledException(entry.task.id);
    final embInfo = manifest.embeddingModel;
    final vecInfo = manifest.packs[language]?.modules?.vectors;
    if (vecInfo == null) {
      entry.skipped = true;
      return;
    }

    final items = <({String id, String sha256, int sizeBytes, bool isModel})>[];
    if (embInfo != null) {
      final embInstalled = resources.isModulePresent(
        embInfo.file,
        isModel: true,
      );
      if (!embInstalled) {
        items.add((
          id: embInfo.file,
          sha256: embInfo.sha256,
          sizeBytes: embInfo.sizeBytes,
          isModel: true,
        ));
      }
    }
    if (!resources.isModulePresent(vecInfo.file)) {
      items.add((
        id: vecInfo.file,
        sha256: vecInfo.sha256,
        sizeBytes: vecInfo.sizeBytes,
        isModel: false,
      ));
    }
    if (items.isNotEmpty) {
      await _runResourceBatch(entry, items: items);
    }
    if (entry.canceled) throw InstallCanceledException(entry.task.id);
    semanticSearch?.invalidate();
    if (semanticSearch != null) {
      unawaited(semanticSearch!.warmUp([language]));
    }
    await onSemanticInstalled?.call(language);
  }

  Future<void> _runSpeechModel(
    _ManagedEntry entry, {
    required String language,
    required LockedResource model,
    required bool persistSelection,
  }) async {
    final vad = requiredVadModelFor(model.id);
    final missing = <LockedResource>[
      if (!resources.isModelPresent(model.id)) model,
      // coverage:ignore-start
      if (vad != null && !resources.isModelPresent(vad.id)) vad,
      // coverage:ignore-end
    ];
    if (missing.isEmpty) return;

    entry.resourceIds = [for (final r in missing) r.id];
    final totalBytes = missing.fold<int>(0, (sum, r) => sum + r.sizeBytes);
    var completedBytes = 0;
    var activeId = missing.first.id;
    _updateTask(
      entry,
      entry.task.copyWith(
        resourceIds: List<String>.unmodifiable(entry.resourceIds),
        totalBytes: totalBytes,
        receivedBytes: 0,
      ),
    );
    entry.subscription = resources.states.listen((update) {
      if (isClosed ||
          entry.canceled ||
          update.id != activeId ||
          update.phase != ResourcePhase.downloading) {
        return;
      }
      final raw = completedBytes + update.receivedBytes;
      final received = totalBytes > 0 ? raw.clamp(0, totalBytes) : raw;
      _updateTask(
        entry,
        entry.task.copyWith(receivedBytes: received, totalBytes: totalBytes),
      );
    });

    for (final resource in missing) {
      if (entry.canceled) throw InstallCanceledException(resource.id);
      activeId = resource.id;
      await resources.installSpeechModel(resource);
      if (entry.canceled) throw InstallCanceledException(resource.id);
      completedBytes += resource.sizeBytes;
      _updateTask(
        entry,
        entry.task.copyWith(
          receivedBytes: completedBytes,
          totalBytes: totalBytes,
        ),
      );
    }

    if (persistSelection) {
      await _persistSpeechSelection(language, model);
      onSpeechModelInstalled?.call(model.id, language: language);
    }
  }

  Future<void> _runLanguageCatalog(
    _ManagedEntry entry,
    String language,
    Future<void> Function(String lang, {required bool enabled})
    onToggleLanguage,
  ) async {
    entry.subscription = resources.states.listen((update) {
      if (isClosed || entry.canceled) return;
      if (!corpusPackCandidates(language).contains(update.id)) {
        return;
      }
      if (update.phase == ResourcePhase.extracting) {
        _updateTask(
          entry,
          entry.task.copyWith(
            status: DownloadTaskStatus.extracting,
            receivedBytes: update.receivedBytes,
            totalBytes: update.totalBytes,
          ),
        );
        return;
      }
      if (update.phase == ResourcePhase.preparing) {
        _updateTask(
          entry,
          entry.task.copyWith(
            status: DownloadTaskStatus.preparing,
            receivedBytes: 0,
            totalBytes: 0,
          ),
        );
        return;
      }
      if (update.phase != ResourcePhase.downloading) return;
      _updateTask(
        entry,
        entry.task.copyWith(
          status: DownloadTaskStatus.downloading,
          receivedBytes: update.receivedBytes,
          totalBytes: update.totalBytes > 0
              ? update.totalBytes
              : entry.task.totalBytes,
        ),
      );
    });
    await onToggleLanguage(language, enabled: true);
    if (entry.canceled) throw InstallCanceledException(entry.task.id);
  }

  Future<void> _runAuthorPoems(
    _ManagedEntry entry, {
    required String authorName,
    required PoetryRepository poetry,
    String? language,
    List<String>? languages,
  }) async {
    await poetry.downloadAuthorPoems(
      authorName,
      language: language,
      languages: languages,
      isCancelled: () => entry.canceled || isClosed,
      onProgress: (completed, total) {
        if (entry.canceled || isClosed) return;
        _updateTask(
          entry,
          entry.task.copyWith(
            completedCount: completed,
            totalCount: total,
          ),
        );
      },
    );
    if (entry.canceled) throw InstallCanceledException(entry.task.id);
  }

  Future<void> _runResourceBatch(
    _ManagedEntry entry, {
    required List<({String id, String sha256, int sizeBytes, bool isModel})>
    items,
  }) async {
    entry.resourceIds = [for (final item in items) item.id];
    final totalBytes = items.fold<int>(0, (sum, item) => sum + item.sizeBytes);
    var completedBytes = 0;
    var activeId = items.first.id;
    _updateTask(
      entry,
      entry.task.copyWith(
        resourceIds: List<String>.unmodifiable(entry.resourceIds),
        totalBytes: totalBytes,
        receivedBytes: 0,
      ),
    );
    entry.subscription = resources.states.listen((update) {
      if (isClosed || entry.canceled || update.id != activeId) return;
      if (update.phase == ResourcePhase.extracting) {
        _updateTask(
          entry,
          entry.task.copyWith(
            status: DownloadTaskStatus.extracting,
            receivedBytes: update.receivedBytes,
            totalBytes: update.totalBytes,
          ),
        );
        return;
      }
      if (update.phase == ResourcePhase.preparing) {
        _updateTask(
          entry,
          entry.task.copyWith(
            status: DownloadTaskStatus.preparing,
            receivedBytes: 0,
            totalBytes: 0,
          ),
        );
        return;
      }
      if (update.phase != ResourcePhase.downloading) return;
      final raw = completedBytes + update.receivedBytes;
      final received = totalBytes > 0 ? raw.clamp(0, totalBytes) : raw;
      _updateTask(
        entry,
        entry.task.copyWith(
          status: DownloadTaskStatus.downloading,
          receivedBytes: received,
          totalBytes: totalBytes,
        ),
      );
    });
    for (final item in items) {
      if (entry.canceled) throw InstallCanceledException(item.id);
      activeId = item.id;
      await resources.installModule(
        item.id,
        manifestClient.resourceUrl(item.id).toString(),
        item.sha256,
        sizeBytes: item.sizeBytes,
        isModel: item.isModel,
        fallbackUrl: manifestClient.fallbackResourceUrl(item.id)?.toString(),
      );
      if (entry.canceled) throw InstallCanceledException(item.id);
      completedBytes += item.sizeBytes;
      _updateTask(
        entry,
        entry.task.copyWith(
          receivedBytes: completedBytes,
          totalBytes: totalBytes,
        ),
      );
    }
  }

  Future<void> _persistSpeechSelection(
    String language,
    LockedResource model,
  ) async {
    final resolver = resolvePrefs;
    if (resolver == null) return;
    try {
      final prefs = await resolver();
      await prefs.setString(
        selectedSpeechModelPrefKeyForLanguage(language),
        model.id,
      );
      await prefs.setString(selectedSpeechModelPrefKey, model.id);
      await prefs.setString('installed_model_id', model.id);
      await prefs.setString('installed_model_sha256', model.sha256);
      await prefs.setBool('speech_model_deferred', false);
    } on Object catch (_) {}
  }

  void _updateTask(_ManagedEntry entry, DownloadTask task) {
    entry.task = task;
    _putTask(task);
  }

  void _putTask(DownloadTask task) {
    if (isClosed) return;
    emit(DownloadManagerState(tasks: {...state.tasks, task.id: task}));
  }

  @override
  Future<void> close() async {
    for (final entry in _entries.values) {
      await entry.subscription?.cancel();
      entry.subscription = null;
    }
    await _eventsController.close();
    return super.close();
  }
}

class _ManagedEntry {
  _ManagedEntry({
    required this.task,
    required this.resourceIds,
    required this.runner,
  });

  DownloadTask task;
  List<String> resourceIds;
  final Future<void> Function(_ManagedEntry entry) runner;
  final Completer<bool> completer = Completer<bool>();
  // ignore: cancel_subscriptions -- canceled on settle, cancel, and close.
  StreamSubscription<ResourceState>? subscription;
  bool started = false;
  bool canceled = false;
  bool skipped = false;
}
