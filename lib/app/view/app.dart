import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/db/connection/study_connection.dart';
import 'package:mneme/db/database.dart';
import 'package:mneme/db/study_database.dart';
import 'package:mneme/features/home/view/home_page.dart';
import 'package:mneme/features/onboarding/view/onboarding_page.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/repository/study_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Opens the corpus database for [language]. The app owns the returned
/// database and closes it when the language is disabled or disposed.
typedef AppDatabaseOpener = AppDatabase Function(String language);

/// Opens the persistent study database. The app owns the returned database and
/// closes it on dispose.
typedef StudyDatabaseOpener = StudyDatabase Function();

/// Root widget. Owns the open corpus databases for active languages and the
/// repositories derived from them.
class App extends StatefulWidget {
  const App({
    required this.databaseOpener,
    required this.resources,
    required this.manifestClient,
    this.studyDatabaseOpener,
    this.prefs,
    this.speechModel,
    super.key,
  });

  final AppDatabaseOpener databaseOpener;
  final StudyDatabaseOpener? studyDatabaseOpener;
  final ResourceRepository resources;
  final CorpusManifestClient manifestClient;

  /// Injectable preferences; defaults to [SharedPreferences.getInstance].
  final Future<SharedPreferences>? prefs;

  /// Speech model installed during onboarding; defaults to the locked model
  /// per language.
  final LockedResource? speechModel;

  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  static const _loading = 'loading';
  static const _onboarding = 'onboarding';

  late final AppPreferencesCubit _preferencesCubit;
  final SelectedSpeechModel _selectedSpeechModel = SelectedSpeechModel();
  final Map<String, AppDatabase> _databases = <String, AppDatabase>{};
  String _mode = _loading;
  StudyDatabase? _studyDatabase;
  List<String> _languages = const <String>[];
  late String _language;
  late String _speechModelId;

  @override
  void initState() {
    super.initState();
    _preferencesCubit = AppPreferencesCubit(prefs: widget.prefs);
    unawaited(_preferencesCubit.load());
    unawaited(_restoreState());
  }

  Future<SharedPreferences> _resolvePrefs() async =>
      widget.prefs ?? SharedPreferences.getInstance();

  Future<void> _restoreState() async {
    final prefs = await _resolvePrefs();
    final completed = prefs.getBool('onboarding_completed') ?? false;
    final storedLanguages = resolveSelectedLanguages(prefs);
    if (!mounted) return;

    final isWebSpeechGate = widget.speechModel?.id == webSpeechModelResource.id;
    final validLanguages = <String>[];
    final modelsByLanguage = <String, String>{};
    var intact = completed && storedLanguages.isNotEmpty;

    if (intact) {
      for (final lang in storedLanguages) {
        final model =
            widget.speechModel ??
            speechModelById(resolveSelectedSpeechModelId(prefs, lang));
        final langIntact =
            model != null &&
            widget.resources.isModelPresent(model.id) &&
            (!isTinyAsrModelId(model.id) ||
                widget.resources.isModelPresent(tinyAsrVadModelId)) &&
            widget.resources.isCorpusPackPresent('$lang.db.gz') &&
            prefs.getString('installed_corpus_version') == corpusDataVersion;
        if (langIntact) {
          validLanguages.add(lang);
          modelsByLanguage[lang] = isWebSpeechGate
              ? resolveSelectedSpeechModelId(prefs, lang)
              : model.id;
        }
      }
      intact = validLanguages.isNotEmpty;
    }

    if (intact && storedLanguages.length == 1) {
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

    if (!intact) {
      await prefs.setBool('onboarding_completed', false);
      if (!mounted) return;
      setState(() => _mode = _onboarding);
      return;
    }

    _openLanguages(validLanguages, modelsByLanguage: modelsByLanguage);
  }

  void _openLanguages(
    List<String> languages, {
    required Map<String, String> modelsByLanguage,
  }) {
    setState(() {
      final toClose = _databases.keys
          .where((k) => !languages.contains(k))
          .toList();
      for (final key in toClose) {
        unawaited(_databases.remove(key)?.close() ?? Future<void>.value());
      }
      for (final lang in languages) {
        _databases.putIfAbsent(lang, () => widget.databaseOpener(lang));
      }
      _studyDatabase ??=
          widget.studyDatabaseOpener?.call() ??
          StudyDatabase(openStudyConnection());
      _languages = List<String>.unmodifiable(languages);
      _language = languages.first;
      final primaryModelId =
          modelsByLanguage[_language] ?? speechModelIdForLanguage(_language);
      _speechModelId = primaryModelId;
      _selectedSpeechModel.byLanguage
        ..clear()
        ..addAll(modelsByLanguage);
      _selectedSpeechModel.value = primaryModelId;
      _mode = 'home';
    });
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
    final next = List<String>.from(_languages);
    if (enabled) {
      if (next.contains(language)) return;
      final isWebSpeechGate =
          widget.speechModel?.id == webSpeechModelResource.id;
      if (!widget.resources.isCorpusPackPresent('$language.db.gz')) {
        final pack = await widget.manifestClient.packFor(language);
        await widget.resources.installCorpusPack(
          pack.file,
          widget.manifestClient.packUrl(pack).toString(),
          pack.sha256,
          sizeBytes: pack.sizeBytes,
        );
      }
      if (!isWebSpeechGate && widget.speechModel == null) {
        final defaultModel = speechModelForLanguage(language);
        final tinyInstalled =
            widget.resources.isModelPresent(tinyAsrEnRuUkModelId) &&
            widget.resources.isModelPresent(tinyAsrVadModelId);
        if (!widget.resources.isModelPresent(defaultModel.id) &&
            !tinyInstalled) {
          await widget.resources.installSpeechModel(defaultModel);
          final vad = requiredVadModelFor(defaultModel.id);
          if (vad != null) {
            await widget.resources.installSpeechModel(vad);
          }
        }
      }
      next.add(language);
    } else {
      if (next.length <= 1) return;
      next.remove(language);
    }

    final prefs = await _resolvePrefs();
    await prefs.setStringList(selectedLanguagesPrefKey, next);
    await prefs.setString('selected_language', next.first);
    final modelsByLanguage = <String, String>{
      for (final lang in next)
        lang:
            _selectedSpeechModel.byLanguage[lang] ??
            resolveSelectedSpeechModelId(prefs, lang),
    };
    if (!mounted) return;
    _openLanguages(next, modelsByLanguage: modelsByLanguage);
  }

  @override
  void dispose() {
    for (final db in _databases.values) {
      unawaited(db.close());
    }
    _databases.clear();
    unawaited(_studyDatabase?.close() ?? Future<void>.value());
    unawaited(_preferencesCubit.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final studyDatabase = _studyDatabase;
    final hasDatabases = _databases.isNotEmpty && studyDatabase != null;

    final app = BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
      builder: (context, prefsState) {
        return MaterialApp(
          title: 'Mneme',
          theme: MnemeTheme.light(poemFontSize: prefsState.poemFontSize),
          darkTheme: MnemeTheme.dark(poemFontSize: prefsState.poemFontSize),
          themeMode: prefsState.themeMode,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: switch (_mode) {
            _loading => const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            ),
            _onboarding => OnboardingPage(
              resources: widget.resources,
              manifestClient: widget.manifestClient,
              speechModel: widget.speechModel,
              onCompleted: (language) => _onOnboardingCompleted([language]),
              onLanguagesCompleted: _onOnboardingCompleted,
            ),
            _ => HomePage(
              language: _language,
              languages: _languages,
              speechModelId: _speechModelId,
              onSpeechModelChanged: _onSpeechModelChanged,
              onToggleLanguage: _onToggleLanguage,
            ),
          },
        );
      },
    );

    final withPreferences = BlocProvider<AppPreferencesCubit>.value(
      value: _preferencesCubit,
      child: app,
    );

    if (!hasDatabases) return withPreferences;

    final poetryRepo = _databases.length == 1
        ? PoetryRepository(
            _databases.values.first,
            language: _databases.keys.first,
          )
        : PoetryRepository.multi(_databases);

    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider.value(value: poetryRepo),
        RepositoryProvider.value(value: StudyRepository(studyDatabase)),
        RepositoryProvider.value(value: widget.resources),
        RepositoryProvider.value(value: _selectedSpeechModel),
        RepositoryProvider.value(value: widget.manifestClient),
      ],
      child: withPreferences,
    );
  }
}
