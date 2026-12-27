import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart'
    show onboardingLanguages;
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Settings screen organized into searchable Material 3 category sections:
/// appearance & reading, study pacing, library & offline data, speech
/// recognition models, and data source attribution.
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    required this.language,
    this.languages,
    this.initialModelId,
    this.initialModelsByLanguage,
    this.prefs,
    this.onModelChanged,
    this.onLanguageModelChanged,
    this.onToggleLanguage,
    this.onFtsModuleChanged,
    this.isWeb = kIsWeb,
    this.platform,
    super.key,
  });

  final String language;
  final List<String>? languages;
  final String? initialModelId;
  final Map<String, String>? initialModelsByLanguage;
  final SharedPreferences? prefs;
  final void Function(String modelId)? onModelChanged;
  final void Function(String language, String modelId)? onLanguageModelChanged;
  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final Future<void> Function(String language)? onFtsModuleChanged;
  final bool isWeb;
  final TargetPlatform? platform;

  static Route<void> route({
    required String language,
    List<String>? languages,
    String? initialModelId,
    Map<String, String>? initialModelsByLanguage,
    SharedPreferences? prefs,
    void Function(String modelId)? onModelChanged,
    void Function(String language, String modelId)? onLanguageModelChanged,
    Future<void> Function(String language, {required bool enabled})?
    onToggleLanguage,
    Future<void> Function(String language)? onFtsModuleChanged,
    bool isWeb = kIsWeb,
    TargetPlatform? platform,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => SettingsPage(
        language: language,
        languages: languages,
        initialModelId: initialModelId,
        initialModelsByLanguage: initialModelsByLanguage,
        prefs: prefs,
        onModelChanged: onModelChanged,
        onLanguageModelChanged: onLanguageModelChanged,
        onToggleLanguage: onToggleLanguage,
        onFtsModuleChanged: onFtsModuleChanged,
        isWeb: isWeb,
        platform: platform,
      ),
    );
  }

  T? _maybeRead<T>(BuildContext context) {
    try {
      return context.read<T>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final notificationText = context.l10n.installingResources;
    return BlocProvider(
      create: (context) {
        final resources = context.read<ResourceRepository>()
          ..backgroundNotificationText = notificationText;
        final cubit = SettingsCubit(
          language: language,
          languages: languages,
          resources: resources,
          initialModelId: initialModelId,
          initialModelsByLanguage: initialModelsByLanguage,
          prefs: prefs,
          onModelChanged: onModelChanged,
          onLanguageModelChanged: onLanguageModelChanged,
          manifestClient: _maybeRead<CorpusManifestClient>(context),
          poetry: _maybeRead<PoetryRepository>(context),
          semanticSearch: _maybeRead<SemanticSearchService>(context),
          onFtsModuleChanged: onFtsModuleChanged,
          isWeb: isWeb,
        );
        unawaited(cubit.load());
        return cubit;
      },
      child: SettingsView(
        onToggleLanguage: onToggleLanguage,
        isWeb: isWeb,
        platform: platform,
      ),
    );
  }
}

/// Settings screen body; separated for testability.
class SettingsView extends StatefulWidget {
  const SettingsView({
    this.onToggleLanguage,
    this.isWeb = kIsWeb,
    this.platform,
    super.key,
  });

  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final bool isWeb;
  final TargetPlatform? platform;

  @override
  State<SettingsView> createState() => _SettingsViewState();

  static String _modelTitle(
    AppLocalizations l10n,
    String id, {
    required bool isWeb,
  }) {
    return switch (id) {
      russianSpeechModelId => l10n.modelGigaAmName,
      defaultSpeechModelId => l10n.modelNemotronName,
      _ => id,
    };
  }

  static String _modelDescription(
    AppLocalizations l10n,
    String id, {
    required bool isWeb,
  }) {
    return switch (id) {
      russianSpeechModelId =>
        isWeb ? l10n.modelGigaAmWebDesc : l10n.modelGigaAmDesc,
      defaultSpeechModelId => l10n.modelNemotronDesc,
      _ => '',
    };
  }
}

class _SettingsViewState extends State<SettingsView> {
  static const _busyReason = 'settings_download';
  static final RegExp _whitespacePattern = RegExp(r'\s+');

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  WebSessionController? _webSession;
  Object? _routeToken;

  @override
  void initState() {
    super.initState();
    _webSession = maybeReadWebSession(context);
    _routeToken = _webSession?.registerRoute(const SavedSettingsRoute());
  }

  @override
  void dispose() {
    _searchController.dispose();
    final token = _routeToken;
    if (token != null) {
      _webSession?.unregisterRoute(token);
    }
    _webSession?.setBusy(_busyReason, busy: false);
    super.dispose();
  }

  AppPreferencesCubit? _maybeReadPrefs(BuildContext context) {
    try {
      return context.read<AppPreferencesCubit>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  bool _matchesSearch(Iterable<String> terms) {
    final queryTokens = normalizeForSearch(
      _searchQuery,
    ).split(_whitespacePattern).where((token) => token.isNotEmpty).toList();
    if (queryTokens.isEmpty) return true;
    final haystack = normalizeForSearch(terms.join(' '));
    return queryTokens.every(haystack.contains);
  }

  Future<void> _toggleLanguage(
    BuildContext context,
    SettingsState state,
    String lang,
    bool enabled,
  ) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final active = state.languages.isNotEmpty
        ? state.languages
        : <String>[state.language];
    if (!enabled && active.length <= 1) {
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.atLeastOneLanguageRequired)),
      );
      return;
    }
    final callback = widget.onToggleLanguage;
    if (callback == null) return;
    try {
      await context.read<SettingsCubit>().toggleLanguage(
        lang,
        enabled: enabled,
        onToggleLanguage: callback,
      );
    } on Object catch (error) {
      if (mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text(formatDownloadError(l10n, error))),
        );
      }
    }
  }

  Widget _cardWithDividers(List<Widget> items, {Key? key}) {
    return Card(
      key: key,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            items[i],
          ],
        ],
      ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    SettingsState state, {
    AppPreferencesCubit? prefsCubit,
    AppPreferencesState? prefsState,
  }) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cubit = context.read<SettingsCubit>();

    final activeLanguages =
        (state.languages.isEmpty && state.installedLanguages.isEmpty)
        ? <String>[state.language]
        : state.languages;
    final modelLanguages = activeLanguages.isNotEmpty
        ? activeLanguages
        : onboardingLanguages;

    final sections = <Widget>[];

    // 1. Appearance & reading
    if (prefsCubit != null && prefsState != null) {
      final sectionTitle = l10n.settingsSectionAppearance;
      final appearanceItems = <Widget>[];

      if (_matchesSearch([
        sectionTitle,
        l10n.appearance,
        l10n.themeSystem,
        l10n.themeLight,
        l10n.themeDark,
        l10n.themeStyle,
      ])) {
        appearanceItems.add(
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.appearance,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<ThemeMode>(
                  key: const ValueKey('settings-theme-mode'),
                  segments: [
                    ButtonSegment<ThemeMode>(
                      value: ThemeMode.system,
                      label: Text(l10n.themeSystem),
                      icon: const Icon(Icons.brightness_auto_outlined),
                    ),
                    ButtonSegment<ThemeMode>(
                      value: ThemeMode.light,
                      label: Text(l10n.themeLight),
                      icon: const Icon(Icons.light_mode_outlined),
                    ),
                    ButtonSegment<ThemeMode>(
                      value: ThemeMode.dark,
                      label: Text(l10n.themeDark),
                      icon: const Icon(Icons.dark_mode_outlined),
                    ),
                  ],
                  selected: {prefsState.themeMode},
                  onSelectionChanged: (selection) =>
                      unawaited(prefsCubit.setThemeMode(selection.first)),
                ),
                const SizedBox(height: 16),
                Text(
                  l10n.themeStyle,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                ThemeStylePicker(
                  selected: prefsState.themeStyle,
                  onChanged: (style) =>
                      unawaited(prefsCubit.setThemeStyle(style)),
                ),
              ],
            ),
          ),
        );
      }

      if (_matchesSearch([
        sectionTitle,
        l10n.appLanguage,
        l10n.languageSystem,
        l10n.languageEnglish,
        l10n.languageRussian,
      ])) {
        appearanceItems.add(
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.appLanguage,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 10),
                SegmentedButton<AppLanguage>(
                  key: const ValueKey('settings-app-language'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment<AppLanguage>(
                      value: AppLanguage.system,
                      label: Text(l10n.languageSystem),
                    ),
                    ButtonSegment<AppLanguage>(
                      value: AppLanguage.english,
                      label: Text(l10n.languageEnglish),
                    ),
                    ButtonSegment<AppLanguage>(
                      value: AppLanguage.russian,
                      label: Text(l10n.languageRussian),
                    ),
                  ],
                  selected: {prefsState.appLanguage},
                  onSelectionChanged: (selection) =>
                      unawaited(prefsCubit.setAppLanguage(selection.first)),
                ),
              ],
            ),
          ),
        );
      }

      if (_matchesSearch([
        sectionTitle,
        l10n.readingFontSize,
        l10n.readingFontPreview,
        'font',
        'шрифт',
      ])) {
        appearanceItems.add(
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.readingFontSize,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${prefsState.poemFontSize.round()} px',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
                Slider(
                  key: const ValueKey('settings-font-size-slider'),
                  min: MnemeTypography.minPoemFontSize,
                  max: MnemeTypography.maxPoemFontSize,
                  divisions: 10,
                  value: prefsState.poemFontSize,
                  label: '${prefsState.poemFontSize.round()}',
                  onChanged: (value) =>
                      unawaited(prefsCubit.setPoemFontSize(value)),
                ),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.45,
                    ),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    l10n.readingFontPreview,
                    style: MnemeTypography.poemStyle(
                      context,
                      fontSize: prefsState.poemFontSize,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }

      if (appearanceItems.isNotEmpty) {
        sections.addAll([
          _SettingsSectionHeader(
            icon: Icons.palette_outlined,
            title: sectionTitle,
          ),
          _cardWithDividers(appearanceItems),
        ]);
      }

      // 2. Study
      final studyTitle = l10n.settingsSectionStudy;
      if (_matchesSearch([
        studyTitle,
        l10n.dailyNewChunksSetting,
        l10n.dailyNewChunksHint,
      ])) {
        sections.addAll([
          _SettingsSectionHeader(
            icon: Icons.school_outlined,
            title: studyTitle,
          ),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.dailyNewChunksSetting,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${prefsState.dailyNewChunkLimit}',
                        key: const ValueKey('settings-daily-new-limit-value'),
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.dailyNewChunksHint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  Slider(
                    key: const ValueKey('settings-daily-new-limit-slider'),
                    min: AppPreferencesCubit.minDailyNewChunkLimit.toDouble(),
                    max: AppPreferencesCubit.maxDailyNewChunkLimit.toDouble(),
                    divisions:
                        AppPreferencesCubit.maxDailyNewChunkLimit -
                        AppPreferencesCubit.minDailyNewChunkLimit,
                    value: prefsState.dailyNewChunkLimit.toDouble(),
                    label: '${prefsState.dailyNewChunkLimit}',
                    onChanged: (value) => unawaited(
                      prefsCubit.setDailyNewChunkLimit(value.round()),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ]);
      }
    }

    // 3. Library & offline data
    final offlineTitle = l10n.settingsSectionOfflineData;
    final offlineItems = <Widget>[];
    if (widget.onToggleLanguage != null &&
        _matchesSearch([
          offlineTitle,
          l10n.corpusLanguages,
          l10n.corpusLanguagesHint,
          l10n.languageEnglish,
          l10n.languageRussian,
        ])) {
      offlineItems.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.corpusLanguages,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.corpusLanguagesHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
      for (final lang in onboardingLanguages) {
        final isActive = activeLanguages.contains(lang);
        final isInstalled =
            isActive || (state.installedLanguages[lang] ?? false);
        final label = lang == 'ru'
            ? l10n.languageRussian
            : l10n.languageEnglish;
        if (isInstalled) {
          offlineItems.add(
            CheckboxListTile(
              key: ValueKey('settings-lang-$lang'),
              value: isActive,
              onChanged: state.installingLanguage != null
                  ? null
                  : (checked) => unawaited(
                      _toggleLanguage(context, state, lang, checked ?? false),
                    ),
              title: Text(label),
            ),
          );
        } else {
          final pack = state.manifest?.packs[lang];
          final hasCatalog = pack == null || pack.modules?.catalog != null;
          final sizeBytes = hasCatalog
              ? (pack?.modules?.catalog?.sizeBytes ??
                    fallbackCatalogPackBytes[lang] ??
                    defaultFallbackCorpusPackBytes)
              : pack.sizeBytes;
          offlineItems.add(
            _LanguageInstallRow(
              key: ValueKey('settings-lang-$lang'),
              language: lang,
              title: label,
              description: hasCatalog
                  ? l10n.languageCatalogOnlyDesc
                  : l10n.languageFullCorpusDesc,
              sizeBytes: sizeBytes,
              isInstalling: state.installingLanguage == lang,
              isBusy: state.installingLanguage != null,
              receivedBytes: state.languageReceivedBytes,
              totalBytes: state.languageTotalBytes,
              downloadingLabel: hasCatalog
                  ? l10n.downloadingLanguageCatalog(label)
                  : l10n.downloadingLanguagePack(label),
              onInstall: () =>
                  unawaited(_toggleLanguage(context, state, lang, true)),
              onCancel: cubit.cancelLanguageInstall,
            ),
          );
        }
      }
    }

    if (!widget.isWeb &&
        prefsCubit != null &&
        prefsState != null &&
        _matchesSearch([
          offlineTitle,
          l10n.autoDownloadPoems,
          l10n.autoDownloadPoemsHint,
          l10n.autoDownloadAlways,
          l10n.autoDownloadWifiOnly,
          l10n.autoDownloadOff,
        ])) {
      final mobile = isMobilePlatform(
        isWeb: widget.isWeb,
        platform: widget.platform,
      );
      final selectedPolicy = mobile
          ? prefsState.autoDownloadPolicy
          : (prefsState.autoDownloadPolicy == AutoDownloadPolicy.off
                ? AutoDownloadPolicy.off
                : AutoDownloadPolicy.always);
      offlineItems.add(
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.autoDownloadPoems,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.autoDownloadPoemsHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              SegmentedButton<AutoDownloadPolicy>(
                key: const ValueKey('settings-auto-download-policy'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment<AutoDownloadPolicy>(
                    value: AutoDownloadPolicy.always,
                    label: Text(l10n.autoDownloadAlways),
                  ),
                  if (mobile)
                    ButtonSegment<AutoDownloadPolicy>(
                      value: AutoDownloadPolicy.wifiOnly,
                      label: Text(l10n.autoDownloadWifiOnly),
                    ),
                  ButtonSegment<AutoDownloadPolicy>(
                    value: AutoDownloadPolicy.off,
                    label: Text(l10n.autoDownloadOff),
                  ),
                ],
                selected: {selectedPolicy},
                onSelectionChanged: (selection) => unawaited(
                  prefsCubit.setAutoDownloadPolicy(selection.first),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final moduleRows = _buildOfflineModuleRows(
      l10n: l10n,
      cubit: cubit,
      state: state,
      activeLanguages: activeLanguages,
      sectionTitle: offlineTitle,
      matchesSearch: _matchesSearch,
    );
    final showModuleError =
        state.moduleError != null &&
        _matchesSearch([offlineTitle, l10n.offlineSearchAndModules]);
    if (showModuleError) {
      offlineItems.add(
        Padding(
          padding: const EdgeInsets.all(12),
          child: _DownloadErrorCard(
            key: const ValueKey('settings-module-error'),
            title: l10n.moduleDownloadFailed,
            error: state.moduleError!,
          ),
        ),
      );
    }
    offlineItems.addAll(moduleRows);

    if (offlineItems.isNotEmpty) {
      sections.addAll([
        _SettingsSectionHeader(
          icon: Icons.cloud_download_outlined,
          title: offlineTitle,
        ),
        _cardWithDividers(offlineItems),
      ]);
    }

    // 4. Speech recognition
    final speechTitle = l10n.settingsSectionSpeech;
    final speechItems = <Widget>[];
    for (final lang in modelLanguages) {
      final langLabel = lang == 'ru'
          ? l10n.languageRussian
          : l10n.languageEnglish;
      final langMatches = <Widget>[];
      for (final option in state.optionsFor(lang)) {
        final id = option.resource.id;
        final title = SettingsView._modelTitle(l10n, id, isWeb: state.isWeb);
        final desc = SettingsView._modelDescription(
          l10n,
          id,
          isWeb: state.isWeb,
        );
        if (_matchesSearch([
          speechTitle,
          l10n.speechModel,
          langLabel,
          id,
          title,
          desc,
        ])) {
          langMatches.add(
            _ModelOptionTile(
              option: option,
              selectedModelId: state.selectedIdFor(lang),
              isWeb: state.isWeb,
              downloadingModelId: state.downloadingModelId,
              isDownloadingForThisLanguage:
                  state.downloadingLanguage == null ||
                  state.downloadingLanguage == lang,
              receivedBytes: state.receivedBytes,
              totalBytes: state.totalBytes,
              onSelect: () => unawaited(cubit.selectModel(id, language: lang)),
              onCancel: cubit.cancelDownload,
              onDelete:
                  !state.isWeb &&
                      option.isInstalled &&
                      option.resource.id != state.selectedModelId &&
                      !state.selectedModelIdsByLanguage.values.contains(
                        option.resource.id,
                      )
                  ? () => unawaited(cubit.deleteModel(option.resource.id))
                  : null,
            ),
          );
        }
      }
      if (langMatches.isNotEmpty) {
        if (modelLanguages.length > 1) {
          speechItems.add(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                l10n.speechModelsForLanguage(langLabel),
                style: theme.textTheme.labelLarge?.copyWith(
                  color: scheme.primary,
                ),
              ),
            ),
          );
        }
        speechItems.addAll(langMatches);
      }
    }

    final showSpeechNote = speechItems.isNotEmpty && state.isWeb;
    final showSpeechError =
        state.error != null && _matchesSearch([speechTitle, l10n.speechModel]);
    if (speechItems.isNotEmpty || showSpeechError) {
      final headerWidgets = <Widget>[
        _SettingsSectionHeader(
          icon: Icons.mic_none_outlined,
          title: speechTitle,
        ),
        if (showSpeechNote)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              l10n.webModelSwitchNote,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        if (showSpeechError)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _DownloadErrorCard(
              key: const ValueKey('settings-speech-error'),
              title: l10n.speechModelDownloadFailed,
              error: state.error!,
            ),
          ),
      ];
      sections.addAll(headerWidgets);
      if (speechItems.isNotEmpty) {
        sections.add(_cardWithDividers(speechItems));
      }
    }

    // 5. About & attribution
    final aboutTitle = l10n.settingsSectionAbout;
    if (_matchesSearch([
      aboutTitle,
      l10n.dataSourcesTitle,
      l10n.dataSourcesPoeTree,
      l10n.dataSourcesRussianWikisource,
      l10n.dataSourcesEnglishWikisource,
      l10n.dataSourcesLicenseNote,
    ])) {
      sections.addAll([
        _SettingsSectionHeader(icon: Icons.info_outline, title: aboutTitle),
        Card(
          key: const ValueKey('settings-data-sources'),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SelectionArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.dataSourcesTitle,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.dataSourcesPoeTree,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.dataSourcesRussianWikisource,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.dataSourcesEnglishWikisource,
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    l10n.dataSourcesLicenseNote,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    l10n.dataSourcesAffiliationNote,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ]);
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 680),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: TextField(
                key: const ValueKey('settings-search-field'),
                controller: _searchController,
                decoration: InputDecoration(
                  hintText: l10n.searchSettingsHint,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _searchQuery.isEmpty
                      ? null
                      : IconButton(
                          key: const ValueKey('settings-search-clear'),
                          icon: const Icon(Icons.close),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _searchQuery = '');
                          },
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  isDense: true,
                ),
                onChanged: (value) => setState(() => _searchQuery = value),
              ),
            ),
            if (sections.isEmpty)
              Padding(
                key: const ValueKey('settings-search-empty'),
                padding: const EdgeInsets.symmetric(vertical: 48),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.search_off,
                      size: 40,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      l10n.settingsNoResults,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              )
            else
              ...sections,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final prefsCubit = _maybeReadPrefs(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: BlocConsumer<SettingsCubit, SettingsState>(
        listener: (context, state) {
          final isBusy =
              state.isDownloading ||
              state.activeModules.isNotEmpty ||
              state.installingLanguage != null;
          _webSession?.setBusy(_busyReason, busy: isBusy);
        },
        builder: (context, state) {
          if (prefsCubit != null) {
            return BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
              bloc: prefsCubit,
              builder: (context, prefsState) => _buildContent(
                context,
                state,
                prefsCubit: prefsCubit,
                prefsState: prefsState,
              ),
            );
          }
          return _buildContent(context, state);
        },
      ),
    );
  }
}

class _SettingsSectionHeader extends StatelessWidget {
  const _SettingsSectionHeader({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 20, 4, 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

List<Widget> _buildOfflineModuleRows({
  required AppLocalizations l10n,
  required SettingsCubit cubit,
  required SettingsState state,
  required List<String> activeLanguages,
  required String sectionTitle,
  required bool Function(Iterable<String> terms) matchesSearch,
}) {
  String langLabel(String lang) =>
      lang == 'ru' ? l10n.languageRussian : l10n.languageEnglish;

  final manifest = state.manifest;
  final partialLanguages = [
    for (final lang in activeLanguages)
      if ((state.poemDownloadStats[lang]?.total ?? 0) > 0 &&
          (state.poemDownloadStats[lang]?.downloaded ?? 0) <
              (state.poemDownloadStats[lang]?.total ?? 0))
        lang,
  ];
  final hasAnyInstalled =
      state.embeddingModelInstalled ||
      state.ftsInstalledByLanguage.values.any((v) => v) ||
      state.vectorsInstalledByLanguage.values.any((v) => v);
  if (manifest == null && partialLanguages.isEmpty && !hasAnyInstalled) {
    return const [];
  }

  final rows = <Widget>[];
  for (final lang in partialLanguages) {
    final label = langLabel(lang);
    final stats = state.poemDownloadStats[lang]!;
    final title = l10n.poemTextsOfflineStatus(label);
    if (matchesSearch([
      sectionTitle,
      l10n.offlineSearchAndModules,
      title,
      label,
    ])) {
      rows.add(
        ListTile(
          key: ValueKey('settings-offline-poems-$lang'),
          leading: const Icon(Icons.menu_book_outlined),
          title: Text(title),
          subtitle: Text(
            l10n.offlineAvailableCount(stats.downloaded, stats.total),
          ),
        ),
      );
    }
  }

  final embInfo = manifest?.embeddingModel;
  for (final lang in activeLanguages) {
    final label = langLabel(lang);
    final modules = manifest?.packs[lang]?.modules;
    final vecInfo = modules?.vectors;
    final vecInstalled = state.vectorsInstalledByLanguage[lang] ?? false;
    final semanticInstalled = state.embeddingModelInstalled && vecInstalled;
    final canInstallSemantic =
        vecInfo != null && (embInfo != null || state.embeddingModelInstalled);
    if (canInstallSemantic || vecInstalled || semanticInstalled) {
      final title = l10n.semanticSearchTitle(label);
      if (matchesSearch([
        sectionTitle,
        l10n.offlineSearchAndModules,
        title,
        l10n.semanticSearchDesc,
        label,
      ])) {
        final sizeBytes =
            (!semanticInstalled &&
                !state.embeddingModelInstalled &&
                vecInfo != null &&
                embInfo != null)
            ? vecInfo.sizeBytes + embInfo.sizeBytes
            : vecInfo?.sizeBytes;
        final moduleKey = 'semantic:$lang';
        final progress = state.activeModules[moduleKey];
        rows.add(
          _ModuleRow(
            key: ValueKey('settings-module-semantic-$lang'),
            title: title,
            description: l10n.semanticSearchDesc,
            sizeBytes: sizeBytes,
            isInstalled: semanticInstalled,
            isDownloading: progress != null,
            isBusy: progress != null,
            receivedBytes: progress?.receivedBytes ?? 0,
            totalBytes: progress?.totalBytes ?? 0,
            onInstall: canInstallSemantic
                ? () => unawaited(cubit.installSemanticSearch(lang))
                : null,
            onRemove: () => unawaited(cubit.removeSemanticSearch(lang)),
            onCancel: () => cubit.cancelModuleDownload(moduleKey),
            cancelKey: ValueKey('settings-module-cancel-semantic-$lang'),
          ),
        );
      }
    }

    final ftsInfo = modules?.fts;
    final ftsInstalled = state.ftsInstalledByLanguage[lang] ?? false;
    if (ftsInfo != null || ftsInstalled) {
      final title = l10n.ftsIndexTitle(label);
      if (matchesSearch([
        sectionTitle,
        l10n.offlineSearchAndModules,
        title,
        l10n.ftsSearchDesc,
        label,
      ])) {
        final id = ftsInfo?.file ?? '$lang.fts.db.gz';
        final progress = state.activeModules[id];
        rows.add(
          _ModuleRow(
            key: ValueKey('settings-module-fts-$lang'),
            title: title,
            description: l10n.ftsSearchDesc,
            sizeBytes: ftsInfo?.sizeBytes,
            isInstalled: ftsInstalled,
            isDownloading: progress != null,
            isBusy: progress != null,
            receivedBytes: progress?.receivedBytes ?? 0,
            totalBytes: progress?.totalBytes ?? 0,
            onInstall: ftsInfo == null
                ? null
                : () => unawaited(cubit.installFtsModule(lang)),
            onRemove: () => unawaited(cubit.removeFtsModule(lang)),
            onCancel: () => cubit.cancelModuleDownload(id),
            cancelKey: ValueKey('settings-module-cancel-fts-$lang'),
          ),
        );
      }
    }
  }

  return rows;
}

class _ModelOptionTile extends StatelessWidget {
  const _ModelOptionTile({
    required this.option,
    required this.selectedModelId,
    required this.isWeb,
    required this.downloadingModelId,
    required this.isDownloadingForThisLanguage,
    required this.receivedBytes,
    required this.totalBytes,
    required this.onSelect,
    required this.onCancel,
    this.onDelete,
  });

  final SpeechModelOption option;
  final String selectedModelId;
  final bool isWeb;
  final String? downloadingModelId;
  final bool isDownloadingForThisLanguage;
  final int receivedBytes;
  final int totalBytes;
  final VoidCallback onSelect;
  final VoidCallback onCancel;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final id = option.resource.id;
    final isSelected = id == selectedModelId;
    final isThisDownloading =
        isDownloadingForThisLanguage && id == downloadingModelId;
    final isAnyDownloading = downloadingModelId != null;
    final title = SettingsView._modelTitle(l10n, id, isWeb: isWeb);
    final desc = SettingsView._modelDescription(l10n, id, isWeb: isWeb);
    final statusLabel = isWeb
        ? l10n.speechModelWebReady
        : (isThisDownloading
              ? l10n.speechModelDownloading
              : (option.isInstalled
                    ? l10n.speechModelInstalled
                    : l10n.speechModelNotInstalled));

    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: isSelected,
      child: InkWell(
        key: ValueKey('speech-model-$id'),
        onTap: isAnyDownloading ? null : onSelect,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isSelected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: isSelected
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleSmall),
                        if (desc.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(desc, style: theme.textTheme.bodySmall),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Chip(
                    label: Text(statusLabel),
                    visualDensity: VisualDensity.compact,
                  ),
                  if (onDelete != null)
                    IconButton(
                      key: ValueKey('speech-model-delete-$id'),
                      icon: const Icon(Icons.delete_outline),
                      tooltip: l10n.speechModelDeleteTooltip,
                      onPressed: isAnyDownloading ? null : onDelete,
                    ),
                ],
              ),
              if (isThisDownloading) ...[
                const SizedBox(height: 12),
                DownloadProgressBar(
                  label: l10n.speechModelDownloading,
                  receivedBytes: receivedBytes,
                  totalBytes: totalBytes,
                  onCancel: onCancel,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ModuleRow extends StatelessWidget {
  const _ModuleRow({
    required this.title,
    required this.description,
    required this.sizeBytes,
    required this.isInstalled,
    required this.isDownloading,
    required this.isBusy,
    required this.receivedBytes,
    required this.totalBytes,
    required this.onInstall,
    required this.onRemove,
    required this.onCancel,
    required this.cancelKey,
    super.key,
  });

  final String title;
  final String description;
  final int? sizeBytes;
  final bool isInstalled;
  final bool isDownloading;
  final bool isBusy;
  final int receivedBytes;
  final int totalBytes;
  final VoidCallback? onInstall;
  final VoidCallback onRemove;
  final VoidCallback onCancel;
  final Key cancelKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mbLabel = sizeBytes == null
        ? null
        : l10n.sizeMegabytes((sizeBytes! / (1024 * 1024)).toStringAsFixed(1));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    Text(description, style: theme.textTheme.bodySmall),
                    const SizedBox(height: 2),
                    Text(
                      mbLabel ?? l10n.moduleInstalled,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isInstalled)
                TextButton(
                  onPressed: isBusy ? null : onRemove,
                  child: Text(l10n.removeModule),
                )
              else
                FilledButton.tonal(
                  onPressed: isBusy ? null : onInstall,
                  child: Text(l10n.installModule),
                ),
            ],
          ),
          if (isDownloading) ...[
            const SizedBox(height: 10),
            DownloadProgressBar(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              onCancel: onCancel,
              cancelKey: cancelKey,
            ),
          ],
        ],
      ),
    );
  }
}

class _LanguageInstallRow extends StatelessWidget {
  const _LanguageInstallRow({
    required this.language,
    required this.title,
    required this.description,
    required this.sizeBytes,
    required this.isInstalling,
    required this.isBusy,
    required this.receivedBytes,
    required this.totalBytes,
    required this.downloadingLabel,
    required this.onInstall,
    required this.onCancel,
    super.key,
  });

  final String language;
  final String title;
  final String description;
  final int sizeBytes;
  final bool isInstalling;
  final bool isBusy;
  final int receivedBytes;
  final int totalBytes;
  final String downloadingLabel;
  final VoidCallback onInstall;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final mbLabel = l10n.sizeMegabytes(
      (sizeBytes / (1024 * 1024)).toStringAsFixed(1),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    Text(description, style: theme.textTheme.bodySmall),
                    const SizedBox(height: 2),
                    Text(
                      mbLabel,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                key: ValueKey('settings-lang-install-$language'),
                onPressed: isBusy ? null : onInstall,
                child: Text(l10n.installModule),
              ),
            ],
          ),
          if (isInstalling) ...[
            const SizedBox(height: 10),
            DownloadProgressBar(
              label: downloadingLabel,
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              onCancel: onCancel,
              cancelKey: ValueKey('settings-lang-cancel-$language'),
            ),
          ],
        ],
      ),
    );
  }
}

class _DownloadErrorCard extends StatelessWidget {
  const _DownloadErrorCard({
    required this.title,
    required this.error,
    super.key,
  });

  final String title;
  final Object error;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final icon = isNetworkDownloadError(error)
        ? Icons.wifi_off_outlined
        : Icons.error_outline;

    return Card(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: scheme.onErrorContainer, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    formatDownloadError(l10n, error),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
