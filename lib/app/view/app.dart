import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/db/connection/study_connection.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/diagnostics/diagnostic_log_store.dart';
import 'package:mneme/features/diagnostics/diagnostics_launcher.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/import/share_intent_service.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart'
    show onboardingLanguages;
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_l10n.dart';
import 'package:mneme/features/reminders/study_reminder_service.dart';
import 'package:mneme/features/search/voice/voice_fts_index_hint.dart';
import 'package:mneme/features/search/voice/voice_search_controller.dart'
    show VoiceDriverFactory;
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/recitation/cross_script_phonetics.dart';
import 'package:mneme/recitation/number_normalizer.dart';
import 'package:mneme/recitation/phonetics/uccharan_phonemizer.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/auto_download_guard.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/corpus_shard_loader.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/fts_database.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';
import 'package:mneme/search/semantic_search_backend.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Callback wrapper allowing descendant screens to request a reminder resync.
class StudyReminderSyncTrigger {
  const StudyReminderSyncTrigger(this.sync);

  /// Recomputes and updates upcoming local study reminders.
  final VoidCallback sync;
}

/// Opens the corpus database for [language]. The app owns the returned
/// database and closes it when the language is disabled or disposed.
typedef AppDatabaseOpener = AppDatabase Function(String language);

/// Opens the optional L2 full-text index database for [language], returning
/// `null` when the module is not installed locally.
typedef FtsDatabaseOpener = Future<FtsDatabase?> Function(String language);

/// Unpacks a freshly downloaded corpus archive for [language] before opening
/// the database.
typedef CorpusDatabasePreparer = Future<void> Function(String language);

/// Opens the persistent study database. The app owns the returned database and
/// closes it on dispose.
typedef StudyDatabaseOpener = StudyDatabase Function();

/// Creates the optional G2P phonemizer for cross-script matching. The app owns
/// the returned instance and disposes it when disposed.
typedef PhonemizerOpener = Phonemizer? Function();

/// Factory that creates a [NumberNormalizer] for recitation alignment.
typedef NumberNormalizerOpener = NumberNormalizer Function();

/// Root widget. Owns the open corpus databases for active languages and the
/// repositories derived from them.
class App extends StatefulWidget {
  const App({
    required this.databaseOpener,
    required this.resources,
    required this.manifestClient,
    this.corpusPreparer,
    this.ftsDatabaseOpener,
    this.studyDatabaseOpener,
    this.prefs,
    this.speechModel,
    this.phonemizerOpener,
    this.numberNormalizerOpener,
    this.shareIntentService,
    this.webSession,
    this.autoDownloadGuard,
    this.voiceDriverFactory,
    this.diagnosticLogStore,
    this.reminderService,
    super.key,
  });

  final AppDatabaseOpener databaseOpener;
  final CorpusDatabasePreparer? corpusPreparer;
  final FtsDatabaseOpener? ftsDatabaseOpener;
  final StudyDatabaseOpener? studyDatabaseOpener;
  final ResourceRepository resources;
  final CorpusManifestClient manifestClient;

  /// Injectable preferences; defaults to [SharedPreferences.getInstance].
  final Future<SharedPreferences>? prefs;

  /// Speech model installed during onboarding; defaults to the locked model
  /// per language.
  final LockedResource? speechModel;

  /// Optional factory for the G2P phonemizer; defaults to
  /// [UccharanPhonemizer.tryCreate].
  final PhonemizerOpener? phonemizerOpener;

  /// Optional factory for the CLDR RBNF number normalizer; defaults to
  /// [CldrNumberNormalizer.new].
  final NumberNormalizerOpener? numberNormalizerOpener;

  /// Optional share-intent bridge for Android `ACTION_SEND` / `ACTION_VIEW`.
  final ShareIntentService? shareIntentService;

  /// Optional web session controller for persisting UI state across deploys.
  final WebSessionController? webSession;

  /// Optional guard enforcing auto-download policy; defaults to a new
  /// [AutoDownloadGuard] bound to the app's [AppPreferencesCubit].
  final AutoDownloadGuard? autoDownloadGuard;

  /// Optional factory for injecting fake recitation drivers in widget tests.
  final VoiceDriverFactory? voiceDriverFactory;

  /// Optional shared local diagnostic ring-buffer store.
  final DiagnosticLogStore? diagnosticLogStore;

  /// Optional local study reminder scheduler service.
  final StudyReminderService? reminderService;

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> with WidgetsBindingObserver {
  static const _loading = 'loading';
  static const _onboarding = 'onboarding';

  final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();
  late final AppPreferencesCubit _preferencesCubit;
  late final AutoDownloadGuard _autoDownloadGuard;
  late final DiagnosticLogStore _logStore;
  late final bool _ownsLogStore;
  late final StudyReminderService _reminderService;
  late final bool _ownsReminderService;
  late final StudyReminderSyncTrigger _reminderSyncTrigger;
  StreamSubscription<void>? _reminderTapSub;
  StreamSubscription<AppPreferencesState>? _prefsSub;
  late final SemanticSearchService _semanticSearch;
  late final ManifestCorpusShardLoader _shardLoader;
  late final DownloadManagerCubit _downloadManager;
  StreamSubscription<DownloadManagerState>? _downloadBusySub;
  StreamSubscription<DownloadCompletionEvent>? _downloadEventsSub;
  late final Phonemizer? _phonemizer;
  late final NumberNormalizer _numberNormalizer;
  late final ShareIntentService _shareIntentService;
  late final bool _ownsShareService;
  late final WebSessionController _webSession;
  late final bool _ownsWebSession;
  StreamSubscription<IncomingShare>? _shareSubscription;
  IncomingShare? _pendingShare;
  bool _pendingOpenDue = false;
  StudyReminderConfig _lastReminderConfig = const StudyReminderConfig();
  int _lastDailyNewLimit = AppPreferencesCubit.defaultDailyNewChunkLimit;
  AppLanguage _lastAppLanguage = AppLanguage.system;
  late final Future<void> _prefsLoadFuture;
  final SelectedSpeechModel _selectedSpeechModel = SelectedSpeechModel();
  final Map<String, AppDatabase> _databases = <String, AppDatabase>{};
  final Map<String, FtsDatabase> _ftsDatabases = <String, FtsDatabase>{};
  final Map<String, int> _ftsEpochs = <String, int>{};
  final Set<String> _ftsOpening = <String>{};
  PoetryRepository? _poetryRepository;
  StudyRepository? _studyRepository;
  String _mode = _loading;
  StudyDatabase? _studyDatabase;
  List<String> _languages = const <String>[];
  String _language = 'ru';
  String _speechModelId = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ownsWebSession = widget.webSession == null;
    _webSession = widget.webSession ?? WebSessionController();
    _ownsLogStore = widget.diagnosticLogStore == null;
    _logStore = widget.diagnosticLogStore ?? DiagnosticLogStore();
    _ownsReminderService = widget.reminderService == null;
    _reminderService =
        widget.reminderService ??
        StudyReminderService(
          backend: FlutterLocalNotificationsReminderBackend(),
          onDiagnosticError: (code, error, stackTrace) {
            _logStore.record(
              category: DiagnosticCategory.reminder,
              code: code,
              summary: '$error',
              stackPreview: '$stackTrace',
            );
          },
        );
    _reminderSyncTrigger = StudyReminderSyncTrigger(
      () => unawaited(_syncReminders()),
    );
    _reminderTapSub = _reminderService.onOpenDue.listen(
      (_) => _onReminderOpenDue(),
    );
    _preferencesCubit = AppPreferencesCubit(prefs: widget.prefs);
    _prefsSub = _preferencesCubit.stream.listen((prefsState) {
      if (prefsState.studyReminders != _lastReminderConfig ||
          prefsState.dailyNewChunkLimit != _lastDailyNewLimit ||
          prefsState.appLanguage != _lastAppLanguage) {
        _lastReminderConfig = prefsState.studyReminders;
        _lastDailyNewLimit = prefsState.dailyNewChunkLimit;
        _lastAppLanguage = prefsState.appLanguage;
        unawaited(_syncReminders());
      }
    });
    _autoDownloadGuard =
        widget.autoDownloadGuard ??
        AutoDownloadGuard(preferences: _preferencesCubit);
    _semanticSearch = SemanticSearchService(
      isModulePresent: (id) => widget.resources.isModulePresent(
        id,
        isModel: id == defaultEmbeddingModelId,
      ),
      readModuleBytes: (id) => widget.resources.readGunzippedModuleBytes(
        id,
        isModel: id == defaultEmbeddingModelId,
      ),
      backend: createPlatformSemanticSearchBackend(
        embeddingModelId: defaultEmbeddingModelId,
      ),
    );
    _shardLoader = ManifestCorpusShardLoader(
      manifestClient: widget.manifestClient,
      resources: widget.resources,
    );
    _downloadManager = DownloadManagerCubit(
      resources: widget.resources,
      manifestClient: widget.manifestClient,
      semanticSearch: _semanticSearch,
      onFtsInstalled: _reloadFtsDatabase,
      onSpeechModelInstalled: _onSpeechModelChanged,
      resolvePrefs: _resolvePrefs,
    );
    _downloadBusySub = _downloadManager.stream.listen((dlState) {
      _webSession.setBusy('global_downloads', busy: dlState.hasActiveDownloads);
    });
    _downloadEventsSub = _downloadManager.events.listen(
      _onDownloadCompletionEvent,
    );
    _phonemizer = (widget.phonemizerOpener ?? UccharanPhonemizer.tryCreate)();
    if (_phonemizer case final phonemizer?) {
      unawaited(phonemizer.prepare());
    }
    _numberNormalizer =
        (widget.numberNormalizerOpener ?? CldrNumberNormalizer.new)();
    _ownsShareService = widget.shareIntentService == null;
    _shareIntentService = widget.shareIntentService ?? ShareIntentService();
    _shareSubscription = _shareIntentService.shares.listen(_onIncomingShare);
    unawaited(_checkInitialShare());
    unawaited(_initReminders());
    _prefsLoadFuture = _preferencesCubit.load();
    unawaited(_restoreState());
  }

  Future<void> _initReminders() async {
    await _reminderService.initialize();
    final openedFromReminder = await _reminderService.consumeLaunchOpenDue();
    if (openedFromReminder && mounted) {
      _onReminderOpenDue();
    }
    await _syncReminders();
  }

  void _onReminderOpenDue() {
    if (!mounted) return;
    setState(() => _pendingOpenDue = true);
  }

  void _clearPendingOpenDue() {
    if (!mounted || !_pendingOpenDue) return;
    setState(() => _pendingOpenDue = false);
  }

  Future<void> _syncReminders() async {
    final studyRepo = _studyRepository;
    final poetryRepo = _poetryRepository;
    final ctx = _scaffoldMessengerKey.currentContext;
    if (!mounted || studyRepo == null || poetryRepo == null || ctx == null) {
      return;
    }
    final prefsState = _preferencesCubit.state;
    await _reminderService.sync(
      config: prefsState.studyReminders,
      dataSource: RepositoryStudyReminderDataSource(
        study: studyRepo,
        poetry: poetryRepo,
      ),
      dailyNewChunkLimit: prefsState.dailyNewChunkLimit,
      strings: studyReminderStringsFromL10n(ctx.l10n),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed ||
        state == AppLifecycleState.paused) {
      unawaited(_syncReminders());
    }
  }

  void _onDownloadCompletionEvent(DownloadCompletionEvent event) {
    if (!event.succeeded && !event.canceled && event.error != null) {
      _logStore.record(
        category: DiagnosticCategory.download,
        code: 'download_failed:${event.kind.name}:${event.error.runtimeType}',
        summary: '${event.error}',
      );
    }
    if (!mounted || !event.succeeded || !event.notifyUser) return;
    final messenger = _scaffoldMessengerKey.currentState;
    final ctx = _scaffoldMessengerKey.currentContext;
    if (messenger == null || ctx == null) return;
    final l10n = ctx.l10n;
    final fakeTask = DownloadTask(
      id: event.taskId,
      kind: event.kind,
      language: event.language,
      modelId: event.modelId,
      authorName: event.authorName,
      status: DownloadTaskStatus.completed,
      priority: DownloadPriority.fts,
      createdAt: DateTime.now(),
    );
    final message = l10n.downloadReadySnack(
      localizedDownloadTaskTitle(l10n, fakeTask),
    );
    final screenWidth = MediaQuery.sizeOf(ctx).width;
    final desktopWidth = screenWidth >= 600 ? 480.0 : null;
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: desktopWidth,
        content: Builder(
          builder: (snackContext) {
            final semantics = MnemeSemanticColors.of(snackContext);
            return Row(
              children: [
                Icon(
                  Icons.check_circle_outline,
                  size: 18,
                  color: semantics.success,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(message)),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _checkInitialShare() async {
    final initial = await _shareIntentService.consumeInitialShare();
    if (initial == null || !mounted) return;
    _onIncomingShare(initial);
  }

  void _onIncomingShare(IncomingShare share) {
    if (!mounted) return;
    setState(() => _pendingShare = share);
  }

  void _clearPendingShare() {
    if (!mounted || _pendingShare == null) return;
    setState(() => _pendingShare = null);
  }

  Future<SharedPreferences> _resolvePrefs() async =>
      widget.prefs ?? SharedPreferences.getInstance();

  Future<void> _uninstallCorpusPackSafe(String id) async {
    try {
      if (widget.resources.isCorpusPackPresent(id)) {
        await widget.resources.uninstallCorpusPack(id);
      }
    } on Object catch (_) {}
  }

  Future<void> _uninstallModuleSafe(String id) async {
    try {
      if (widget.resources.isModulePresent(id)) {
        await widget.resources.uninstallModule(id);
      }
    } on Object catch (_) {}
  }

  Future<void> _purgeStaleCorpusResources(SharedPreferences prefs) async {
    for (final lang in onboardingLanguages) {
      await _purgeLanguageResources(prefs, lang);
    }
  }

  Future<void> _purgeLanguageResources(
    SharedPreferences prefs,
    String lang,
  ) async {
    await prefs.remove(installedCorpusVersionPrefKeyForLanguage(lang));
    for (final id in corpusPackCandidates(lang)) {
      await _uninstallCorpusPackSafe(id);
    }
    for (final id in ftsPackCandidates(lang)) {
      await _uninstallModuleSafe(id);
    }
    await _uninstallModuleSafe(vectorIndexFileFor(lang));
  }

  /// Removes installed packs and modules whose SHA-256 no longer matches
  /// [manifest] and stamps the per-language corpus version for languages
  /// that remain installed.
  ///
  /// Files that did not change between corpus releases are kept, so a
  /// release only downloads what actually changed. When [purgeMissing] is
  /// true, resources of languages absent from [manifest] are removed too.
  Future<void> _pruneAgainstManifest(
    SharedPreferences prefs,
    CorpusManifest manifest, {
    bool purgeMissing = false,
  }) async {
    for (final lang in onboardingLanguages) {
      final pack = manifest.packs[lang];
      if (pack == null) {
        if (purgeMissing) await _purgeLanguageResources(prefs, lang);
        continue;
      }
      final catalog = pack.modules?.catalog;
      for (final id in corpusPackCandidates(lang)) {
        if (!widget.resources.isCorpusPackPresent(id)) continue;
        final matchesPrimary =
            id == pack.file &&
            await widget.resources.isCorpusPackInstalled(id, pack.sha256);
        final matchesCatalog =
            catalog != null &&
            id == catalog.file &&
            await widget.resources.isCorpusPackInstalled(
              catalog.file,
              catalog.sha256,
            );
        if (!matchesPrimary && !matchesCatalog) {
          await widget.resources.uninstallCorpusPack(id);
        }
      }
      final fts = pack.modules?.fts;
      for (final ftsId in ftsPackCandidates(lang)) {
        if (!widget.resources.isModulePresent(ftsId)) continue;
        final matchesFts =
            fts != null &&
            ftsId == fts.file &&
            await widget.resources.isModuleInstalled(ftsId, fts.sha256);
        if (!matchesFts) {
          await widget.resources.uninstallModule(ftsId);
        }
      }
      final vec = pack.modules?.vectors;
      final vecId = vectorIndexFileFor(lang);
      if (widget.resources.isModulePresent(vecId) &&
          (vec == null ||
              !await widget.resources.isModuleInstalled(
                vecId,
                vec.sha256,
              ))) {
        await widget.resources.uninstallModule(vecId);
      }
      final versionKey = installedCorpusVersionPrefKeyForLanguage(lang);
      if (widget.resources.isLanguageInstalled(lang)) {
        final verifiedVersion = pack.version.isNotEmpty
            ? pack.version
            : widget.manifestClient.activeVersion;
        await prefs.setString(versionKey, verifiedVersion);
      } else {
        await prefs.remove(versionKey);
      }
    }
  }

  Future<bool> _verifyLanguagesAgainstManifest(
    SharedPreferences prefs,
    List<String> activeLanguages,
  ) async {
    try {
      final manifest = await widget.manifestClient.fetchManifest(retry: false);
      await _pruneAgainstManifest(prefs, manifest);
      return activeLanguages.every(widget.resources.isLanguageInstalled);
    } on Object catch (_) {
      return true;
    }
  }

  Future<CorpusManifest?> _tryFetchManifest() async {
    try {
      return await widget.manifestClient.fetchManifest(retry: false);
    } on Object {
      return null;
    }
  }

  Future<void> _restoreState() async {
    await _prefsLoadFuture;
    final prefs = await _resolvePrefs();
    final completed = prefs.getBool('onboarding_completed') ?? false;
    final corpusSkipped = prefs.getBool('corpus_skipped') ?? false;
    final installedVersion = prefs.getString('installed_corpus_version');
    final storedLanguages = resolveSelectedLanguages(prefs);
    final targetVersion = await widget.manifestClient.resolveTargetVersion();
    if (!mounted) return;
    var offlineStaleCorpusOk = false;
    if (installedVersion != null && installedVersion != targetVersion) {
      final hasInstalled = storedLanguages.any(
        widget.resources.isLanguageInstalled,
      );
      final manifest = await _tryFetchManifest();
      if (!mounted) return;
      if (manifest != null) {
        // Keep every pack and module whose bytes are unchanged in the new
        // release; only changed or dropped files are removed (and, for
        // missing language packs, reinstalled by onboarding).
        await _pruneAgainstManifest(prefs, manifest, purgeMissing: true);
        if (storedLanguages.isNotEmpty &&
            storedLanguages.every(widget.resources.isLanguageInstalled)) {
          await prefs.setString('installed_corpus_version', targetVersion);
        }
      } else if (!hasInstalled) {
        await _purgeStaleCorpusResources(prefs);
      } else {
        offlineStaleCorpusOk = true;
      }
      if (!mounted) return;
    }
    if (!mounted) return;

    if (completed && corpusSkipped && storedLanguages.isEmpty) {
      final modelsByLanguage = <String, String>{
        for (final lang in onboardingLanguages)
          lang: resolveSelectedSpeechModelId(prefs, lang),
      };
      _openLanguages(const <String>[], modelsByLanguage: modelsByLanguage);
      return;
    }

    final isWebSpeechGate = widget.speechModel?.id == webSpeechModelResource.id;
    final speechDeferred =
        isWebSpeechGate || (prefs.getBool('speech_model_deferred') ?? false);
    final validLanguages = <String>[];
    final modelsByLanguage = <String, String>{};
    var intact = completed && storedLanguages.isNotEmpty;

    if (intact) {
      for (final lang in storedLanguages) {
        final model =
            widget.speechModel ??
            speechModelById(resolveSelectedSpeechModelId(prefs, lang));
        final modelReady =
            speechDeferred ||
            storedLanguages.length > 1 ||
            (model != null && widget.resources.isModelPresent(model.id));
        final versionOk =
            offlineStaleCorpusOk ||
            prefs.getString('installed_corpus_version') == targetVersion;
        final langIntact =
            modelReady &&
            widget.resources.isLanguageInstalled(lang) &&
            versionOk;
        if (langIntact) {
          validLanguages.add(lang);
          modelsByLanguage[lang] = speechDeferred || storedLanguages.length > 1
              ? resolveSelectedSpeechModelId(prefs, lang)
              : model!.id;
        }
      }
      intact = validLanguages.isNotEmpty;
    }

    if (intact && storedLanguages.length == 1 && !speechDeferred) {
      final singleLang = validLanguages.first;
      final model =
          widget.speechModel ??
          speechModelById(resolveSelectedSpeechModelId(prefs, singleLang));
      if (model != null &&
          (prefs.getString('installed_model_id') != model.id ||
              prefs.getString('installed_model_sha256') != model.sha256)) {
        intact = false;
      }
    }

    if (intact &&
        !offlineStaleCorpusOk &&
        validLanguages.any(
          (lang) =>
              prefs.getString(installedCorpusVersionPrefKeyForLanguage(lang)) !=
              targetVersion,
        )) {
      intact = await _verifyLanguagesAgainstManifest(prefs, validLanguages);
      if (!mounted) return;
    }

    if (!intact) {
      await prefs.setBool('onboarding_completed', false);
      if (!mounted) return;
      setState(() => _mode = _onboarding);
      return;
    }

    _openLanguages(validLanguages, modelsByLanguage: modelsByLanguage);
  }

  Future<void> _reloadFtsDatabase(String language) async {
    final opener = widget.ftsDatabaseOpener;
    if (opener == null) return;
    final epoch = (_ftsEpochs[language] ?? 0) + 1;
    _ftsEpochs[language] = epoch;
    _ftsOpening.add(language);
    try {
      final previous = _ftsDatabases.remove(language);
      _poetryRepository?.setFtsDatabase(language, null);
      if (previous != null) {
        await previous.close();
      }
      final opened = await opener(language);
      if (!mounted || _ftsEpochs[language] != epoch) {
        await opened?.close();
        return;
      }
      if (opened != null) {
        _ftsDatabases[language] = opened;
        _poetryRepository?.setFtsDatabase(language, opened);
      }
      setState(() {});
    } finally {
      if (_ftsEpochs[language] == epoch) {
        _ftsOpening.remove(language);
      }
    }
  }

  Future<void> _syncFtsDatabases(List<String> languages) async {
    final opener = widget.ftsDatabaseOpener;
    if (opener == null) return;
    final toClose = <String>{
      ..._ftsDatabases.keys,
      ..._ftsOpening,
    }.where((k) => !languages.contains(k)).toList();
    for (final key in toClose) {
      _ftsEpochs[key] = (_ftsEpochs[key] ?? 0) + 1;
      _ftsOpening.remove(key);
      _poetryRepository?.setFtsDatabase(key, null);
      unawaited(_ftsDatabases.remove(key)?.close() ?? Future<void>.value());
    }
    var changed = toClose.isNotEmpty;
    for (final lang in languages) {
      if (_ftsDatabases.containsKey(lang) || _ftsOpening.contains(lang)) {
        continue;
      }
      final epoch = (_ftsEpochs[lang] ?? 0) + 1;
      _ftsEpochs[lang] = epoch;
      _ftsOpening.add(lang);
      try {
        final opened = await opener(lang);
        if (!mounted) {
          await opened?.close();
          return;
        }
        if (_ftsEpochs[lang] != epoch) {
          await opened?.close();
          continue;
        }
        if (opened != null) {
          _ftsDatabases[lang] = opened;
          _poetryRepository?.setFtsDatabase(lang, opened);
          changed = true;
        }
      } finally {
        if (_ftsEpochs[lang] == epoch) {
          _ftsOpening.remove(lang);
        }
      }
    }
    if (changed && mounted) {
      setState(() {});
    }
  }

  void _openLanguages(
    List<String> languages, {
    required Map<String, String> modelsByLanguage,
  }) {
    final removedDbs = <AppDatabase>[];
    setState(() {
      final toClose = _databases.keys
          .where((k) => !languages.contains(k))
          .toList();
      for (final key in toClose) {
        final removed = _databases.remove(key);
        if (removed != null) {
          removedDbs.add(removed);
        }
      }
      for (final lang in languages) {
        _databases.putIfAbsent(lang, () => widget.databaseOpener(lang));
      }
      final studyDb = _studyDatabase ??=
          widget.studyDatabaseOpener?.call() ??
          StudyDatabase(openStudyConnection());
      _studyRepository ??= StudyRepository(studyDb);
      if (_poetryRepository == null) {
        _poetryRepository = PoetryRepository.multi(
          _databases,
          ftsDatabases: _ftsDatabases,
          semanticSearch: _semanticSearch,
          shardLoader: _shardLoader,
          userPoemsDb: studyDb,
        );
      } else {
        _poetryRepository!.updateDatabases(_databases);
      }
      _languages = List<String>.unmodifiable(languages);
      _language = languages.isNotEmpty ? languages.first : 'ru';
      final primaryModelId =
          modelsByLanguage[_language] ?? speechModelIdForLanguage(_language);
      _speechModelId = primaryModelId;
      _selectedSpeechModel.byLanguage
        ..clear()
        ..addAll(modelsByLanguage);
      for (final lang in onboardingLanguages) {
        _selectedSpeechModel.byLanguage.putIfAbsent(
          lang,
          () => speechModelIdForLanguage(lang),
        );
      }
      _selectedSpeechModel.value = primaryModelId;
      _mode = 'home';
    });
    for (final db in removedDbs) {
      unawaited(db.close());
    }
    unawaited(_syncFtsDatabases(languages));
    if (languages.isNotEmpty) {
      unawaited(_semanticSearch.warmUp(languages));
    }
    unawaited(_syncReminders());
  }

  Future<void> _onOnboardingCompleted(List<String> languages) async {
    final prefs = await _resolvePrefs();
    final isWebSpeechGate = widget.speechModel?.id == webSpeechModelResource.id;
    final modelsByLanguage = <String, String>{};
    for (final lang in languages) {
      modelsByLanguage[lang] = isWebSpeechGate
          ? resolveSelectedSpeechModelId(prefs, lang)
          : (widget.speechModel ??
                    speechModelById(
                      resolveSelectedSpeechModelId(prefs, lang),
                    ) ??
                    speechModelForLanguage(lang)) // coverage:ignore-line
                .id;
    }
    if (!mounted) return;
    _openLanguages(languages, modelsByLanguage: modelsByLanguage);
  }

  void _onSpeechModelChanged(String modelId, {String? language}) {
    if (!mounted) return;
    final targetLang = language ?? _language;
    setState(() {
      if (targetLang == _language) {
        _speechModelId = modelId;
      }
      _selectedSpeechModel.setForLanguage(targetLang, modelId);
    });
  }

  Future<void> _onToggleLanguage(
    String language, {
    required bool enabled,
  }) async {
    final prefs = await _resolvePrefs();
    final next = List<String>.from(_languages);
    if (enabled) {
      if (next.contains(language)) return;
      final targetVersion = await widget.manifestClient.resolveTargetVersion();
      var installedVer = targetVersion;
      final needsInstall =
          !widget.resources.isLanguageInstalled(language) ||
          prefs.getString(installedCorpusVersionPrefKeyForLanguage(language)) !=
              targetVersion;
      if (needsInstall) {
        final pack = await widget.manifestClient.packFor(language);
        installedVer = pack.version.isNotEmpty
            ? pack.version
            : widget.manifestClient.activeVersion;
        final catalog = pack.modules?.catalog;
        final targetFile = catalog?.file ?? pack.file;
        final targetUrl = catalog != null
            ? widget.manifestClient.resourceUrl(catalog.file)
            : widget.manifestClient.packUrl(pack);
        final targetSha = catalog?.sha256 ?? pack.sha256;
        final targetSize = catalog?.sizeBytes ?? pack.sizeBytes;
        await widget.resources.installCorpusPack(
          targetFile,
          targetUrl.toString(),
          targetSha,
          sizeBytes: targetSize,
          fallbackUrl: widget.manifestClient
              .fallbackResourceUrl(targetFile)
              ?.toString(),
        );
        for (final otherId in corpusPackCandidates(language)) {
          if (otherId != targetFile) {
            await _uninstallCorpusPackSafe(otherId);
          }
        }
        await widget.corpusPreparer?.call(language);
        await prefs.setString(
          installedCorpusVersionPrefKeyForLanguage(language),
          installedVer,
        );
      }
      next.add(language);
      await prefs.setString('installed_corpus_version', installedVer);
      await prefs.setBool('onboarding_completed', true);
      await prefs.setBool('corpus_skipped', false);
    } else {
      if (next.length <= 1) return;
      next.remove(language);
    }

    await prefs.setStringList(selectedLanguagesPrefKey, next);
    await prefs.setString('selected_language', next.first);
    final modelsByLanguage = <String, String>{
      for (final lang in next) lang: ?_selectedSpeechModel.byLanguage[lang],
    };
    if (!mounted) return;
    _openLanguages(next, modelsByLanguage: modelsByLanguage);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_reminderTapSub?.cancel());
    unawaited(_prefsSub?.cancel());
    if (_ownsReminderService) {
      _reminderService.dispose();
    }
    if (_ownsLogStore) {
      _logStore.dispose();
    }
    unawaited(_shareSubscription?.cancel());
    unawaited(_downloadBusySub?.cancel());
    unawaited(_downloadEventsSub?.cancel());
    unawaited(_downloadManager.close());
    if (_ownsShareService) {
      _shareIntentService.dispose();
    }
    for (final db in _databases.values) {
      unawaited(db.close());
    }
    _databases.clear();
    for (final fts in _ftsDatabases.values) {
      unawaited(fts.close());
    }
    _ftsDatabases.clear();
    unawaited(_studyDatabase?.close() ?? Future<void>.value());
    unawaited(_preferencesCubit.close());
    _semanticSearch.dispose();
    _phonemizer?.dispose();
    if (_ownsWebSession) {
      _webSession.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final effectiveLanguages = _languages.isNotEmpty
        ? _languages
        : onboardingLanguages;

    final app = BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
      builder: (context, prefsState) {
        return MaterialApp(
          scaffoldMessengerKey: _scaffoldMessengerKey,
          title: 'Mneme',
          theme: MnemeTheme.light(
            poemFontSize: prefsState.poemFontSize,
            style: prefsState.themeStyle,
          ),
          darkTheme: MnemeTheme.dark(
            poemFontSize: prefsState.poemFontSize,
            style: prefsState.themeStyle,
          ),
          themeMode: prefsState.themeMode,
          locale: prefsState.appLanguage.locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: switch (_mode) {
            _loading => const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            ),
            _onboarding => OnboardingPage(
              resources: widget.resources,
              manifestClient: widget.manifestClient,
              prepareCorpusDatabase: widget.corpusPreparer,
              speechModel: widget.speechModel,
              onCompleted: (language) => _onOnboardingCompleted([language]),
              onLanguagesCompleted: _onOnboardingCompleted,
            ),
            _ => HomePage(
              language: _language,
              languages: effectiveLanguages,
              corpusLanguages: _languages,
              speechModelId: _speechModelId,
              onSpeechModelChanged: _onSpeechModelChanged,
              onToggleLanguage: _onToggleLanguage,
              onFtsModuleChanged: _reloadFtsDatabase,
              pendingShare: _pendingShare,
              onPendingShareConsumed: _clearPendingShare,
              pendingOpenDue: _pendingOpenDue,
              onPendingOpenDueConsumed: _clearPendingOpenDue,
              voiceDriverFactory: widget.voiceDriverFactory,
            ),
          },
        );
      },
    );

    final withPreferences = MultiRepositoryProvider(
      providers: [
        RepositoryProvider<WebSessionController>.value(value: _webSession),
        RepositoryProvider<DiagnosticLogStoreRef>.value(
          value: DiagnosticLogStoreRef(_logStore),
        ),
        RepositoryProvider<StudyReminderService>.value(value: _reminderService),
        RepositoryProvider<StudyReminderSyncTrigger>.value(
          value: _reminderSyncTrigger,
        ),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<AppPreferencesCubit>.value(value: _preferencesCubit),
          BlocProvider<DownloadManagerCubit>.value(value: _downloadManager),
        ],
        child: app,
      ),
    );

    final poetryRepo = _poetryRepository;
    if (poetryRepo == null) return withPreferences;

    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider.value(value: poetryRepo),
        RepositoryProvider.value(value: _studyRepository!),
        RepositoryProvider.value(value: widget.resources),
        RepositoryProvider.value(value: _selectedSpeechModel),
        RepositoryProvider.value(value: widget.manifestClient),
        RepositoryProvider.value(value: _semanticSearch),
        RepositoryProvider.value(value: _autoDownloadGuard),
        RepositoryProvider.value(value: FtsModuleReloader(_reloadFtsDatabase)),
        if (_phonemizer case final phonemizer?)
          RepositoryProvider<Phonemizer>.value(value: phonemizer),
        RepositoryProvider<NumberNormalizer>.value(value: _numberNormalizer),
      ],
      child: withPreferences,
    );
  }
}
