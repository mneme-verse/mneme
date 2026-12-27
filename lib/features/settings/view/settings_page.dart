import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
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

/// Settings screen with Appearance switcher, live serif font-size slider,
/// multi-select corpus languages, offline search modules, and per-language
/// speech recognition models.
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
    return BlocProvider(
      create: (context) {
        final cubit = SettingsCubit(
          language: language,
          languages: languages,
          resources: context.read<ResourceRepository>(),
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

  static const int _bytesPerMegabyte = 1024 * 1024;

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

  static String _formatProgress(
    AppLocalizations l10n,
    int receivedBytes,
    int totalBytes,
  ) {
    final receivedMb = (receivedBytes / _bytesPerMegabyte).round();
    final totalMb = (totalBytes / _bytesPerMegabyte).round();
    return l10n.downloadProgress(receivedMb, totalMb);
  }
}

class _SettingsViewState extends State<SettingsView> {
  static const _busyReason = 'settings_download';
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
        messenger.showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final prefsCubit = _maybeReadPrefs(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: BlocConsumer<SettingsCubit, SettingsState>(
        listener: (context, state) {
          final isBusy =
              state.isDownloading ||
              state.activeModuleId != null ||
              state.installingLanguage != null;
          _webSession?.setBusy(_busyReason, busy: isBusy);
        },
        builder: (context, state) {
          final activeLanguages =
              (state.languages.isEmpty && state.installedLanguages.isEmpty)
              ? <String>[state.language]
              : state.languages;
          final modelLanguages = activeLanguages.isNotEmpty
              ? activeLanguages
              : onboardingLanguages;

          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  if (prefsCubit != null)
                    BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
                      bloc: prefsCubit,
                      builder: (context, prefsState) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            l10n.appearance,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 10),
                          SegmentedButton<ThemeMode>(
                            key: const ValueKey('settings-theme-mode'),
                            segments: [
                              ButtonSegment<ThemeMode>(
                                value: ThemeMode.system,
                                label: Text(l10n.themeSystem),
                                icon: const Icon(
                                  Icons.brightness_auto_outlined,
                                ),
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
                            onSelectionChanged: (selection) => unawaited(
                              prefsCubit.setThemeMode(selection.first),
                            ),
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
                          const SizedBox(height: 24),
                          Text(
                            l10n.appLanguage,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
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
                            onSelectionChanged: (selection) => unawaited(
                              prefsCubit.setAppLanguage(selection.first),
                            ),
                          ),
                          const SizedBox(height: 24),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.readingFontSize,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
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
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Text(
                                l10n.readingFontPreview,
                                style: MnemeTypography.poemStyle(
                                  context,
                                  fontSize: prefsState.poemFontSize,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 24),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.dailyNewChunksSetting,
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${prefsState.dailyNewChunkLimit}',
                                key: const ValueKey(
                                  'settings-daily-new-limit-value',
                                ),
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
                            key: const ValueKey(
                              'settings-daily-new-limit-slider',
                            ),
                            min: AppPreferencesCubit.minDailyNewChunkLimit
                                .toDouble(),
                            max: AppPreferencesCubit.maxDailyNewChunkLimit
                                .toDouble(),
                            divisions:
                                AppPreferencesCubit.maxDailyNewChunkLimit -
                                AppPreferencesCubit.minDailyNewChunkLimit,
                            value: prefsState.dailyNewChunkLimit.toDouble(),
                            label: '${prefsState.dailyNewChunkLimit}',
                            onChanged: (value) => unawaited(
                              prefsCubit.setDailyNewChunkLimit(value.round()),
                            ),
                          ),
                          const SizedBox(height: 28),
                        ],
                      ),
                    ),
                  if (widget.onToggleLanguage != null) ...[
                    Text(
                      l10n.corpusLanguages,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l10n.corpusLanguagesHint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Card(
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (final lang in onboardingLanguages) ...[
                            if (lang != onboardingLanguages.first)
                              const Divider(height: 1),
                            Builder(
                              builder: (context) {
                                final isActive = activeLanguages.contains(lang);
                                final isInstalled =
                                    isActive ||
                                    (state.installedLanguages[lang] ?? false);
                                final label = lang == 'ru'
                                    ? l10n.languageRussian
                                    : l10n.languageEnglish;
                                if (isInstalled) {
                                  return CheckboxListTile(
                                    key: ValueKey('settings-lang-$lang'),
                                    value: isActive,
                                    onChanged: state.installingLanguage != null
                                        ? null
                                        : (checked) => unawaited(
                                            _toggleLanguage(
                                              context,
                                              state,
                                              lang,
                                              checked ?? false,
                                            ),
                                          ),
                                    title: Text(label),
                                  );
                                }
                                final pack = state.manifest?.packs[lang];
                                final hasCatalog =
                                    pack == null ||
                                    pack.modules?.catalog != null;
                                final sizeBytes = hasCatalog
                                    ? (pack?.modules?.catalog?.sizeBytes ??
                                          fallbackCatalogPackBytes[lang] ??
                                          defaultFallbackCorpusPackBytes)
                                    : pack.sizeBytes;
                                return _LanguageInstallRow(
                                  key: ValueKey('settings-lang-$lang'),
                                  language: lang,
                                  title: label,
                                  description: hasCatalog
                                      ? l10n.languageCatalogOnlyDesc
                                      : l10n.languageFullCorpusDesc,
                                  sizeBytes: sizeBytes,
                                  isInstalling:
                                      state.installingLanguage == lang,
                                  isBusy: state.installingLanguage != null,
                                  receivedBytes: state.languageReceivedBytes,
                                  totalBytes: state.languageTotalBytes,
                                  downloadingLabel: hasCatalog
                                      ? l10n.downloadingLanguageCatalog(label)
                                      : l10n.downloadingLanguagePack(label),
                                  onInstall: () => unawaited(
                                    _toggleLanguage(context, state, lang, true),
                                  ),
                                  onCancel: () => context
                                      .read<SettingsCubit>()
                                      .cancelLanguageInstall(),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 28),
                  ],
                  if (!widget.isWeb && prefsCubit != null)
                    BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
                      bloc: prefsCubit,
                      builder: (context, prefsState) {
                        final mobile = isMobilePlatform(
                          isWeb: widget.isWeb,
                          platform: widget.platform,
                        );
                        final selectedPolicy = mobile
                            ? prefsState.autoDownloadPolicy
                            : (prefsState.autoDownloadPolicy ==
                                      AutoDownloadPolicy.off
                                  ? AutoDownloadPolicy.off
                                  : AutoDownloadPolicy.always);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              l10n.autoDownloadPoems,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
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
                              key: const ValueKey(
                                'settings-auto-download-policy',
                              ),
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
                                prefsCubit.setAutoDownloadPolicy(
                                  selection.first,
                                ),
                              ),
                            ),
                            const SizedBox(height: 28),
                          ],
                        );
                      },
                    ),
                  _OfflineModulesSection(
                    state: state,
                    activeLanguages: activeLanguages,
                  ),
                  Text(
                    l10n.speechModel,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (state.isWeb)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        l10n.webModelSwitchNote,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (state.error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Card(
                        color: scheme.errorContainer,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            '${l10n.speechModelDownloadFailed}: ${state.error}',
                            style: TextStyle(color: scheme.onErrorContainer),
                          ),
                        ),
                      ),
                    ),
                  for (final lang in modelLanguages) ...[
                    if (modelLanguages.length > 1)
                      Padding(
                        padding: const EdgeInsets.only(top: 6, bottom: 8),
                        child: Text(
                          l10n.speechModelsForLanguage(
                            lang == 'ru'
                                ? l10n.languageRussian
                                : l10n.languageEnglish,
                          ),
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: scheme.primary,
                          ),
                        ),
                      ),
                    for (final option in state.optionsFor(lang))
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
                        onSelect: () => unawaited(
                          context.read<SettingsCubit>().selectModel(
                            option.resource.id,
                            language: lang,
                          ),
                        ),
                        onCancel: () =>
                            context.read<SettingsCubit>().cancelDownload(),
                      ),
                  ],
                  const SizedBox(height: 28),
                  Text(
                    l10n.dataSourcesTitle,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Card(
                    key: const ValueKey('settings-data-sources'),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: SelectionArea(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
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
                ],
              ),
            ),
          );
        },
      ),
    );
  }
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

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Semantics(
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
                    ],
                  ),
                  if (isThisDownloading) ...[
                    const SizedBox(height: 12),
                    LinearProgressIndicator(
                      value: totalBytes > 0
                          ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
                          : null,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          totalBytes > 0
                              ? SettingsView._formatProgress(
                                  l10n,
                                  receivedBytes,
                                  totalBytes,
                                )
                              : l10n.speechModelDownloading,
                          style: theme.textTheme.bodySmall,
                        ),
                        TextButton(
                          onPressed: onCancel,
                          child: Text(l10n.cancel),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OfflineModulesSection extends StatelessWidget {
  const _OfflineModulesSection({
    required this.state,
    required this.activeLanguages,
  });

  final SettingsState state;
  final List<String> activeLanguages;

  String _langLabel(AppLocalizations l10n, String lang) =>
      lang == 'ru' ? l10n.languageRussian : l10n.languageEnglish;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final cubit = context.read<SettingsCubit>();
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
      return const SizedBox.shrink();
    }

    final rows = <Widget>[];
    for (final lang in partialLanguages) {
      final stats = state.poemDownloadStats[lang]!;
      rows.add(
        ListTile(
          key: ValueKey('settings-offline-poems-$lang'),
          leading: const Icon(Icons.menu_book_outlined),
          title: Text(l10n.poemTextsOfflineStatus(_langLabel(l10n, lang))),
          subtitle: Text(
            l10n.offlineAvailableCount(stats.downloaded, stats.total),
          ),
        ),
      );
    }

    final embInfo = manifest?.embeddingModel;
    for (final lang in activeLanguages) {
      final label = _langLabel(l10n, lang);
      final modules = manifest?.packs[lang]?.modules;
      final vecInfo = modules?.vectors;
      final vecInstalled = state.vectorsInstalledByLanguage[lang] ?? false;
      final semanticInstalled = state.embeddingModelInstalled && vecInstalled;
      final canInstallSemantic =
          vecInfo != null && (embInfo != null || state.embeddingModelInstalled);
      if (canInstallSemantic || vecInstalled || semanticInstalled) {
        final sizeBytes =
            (!semanticInstalled &&
                !state.embeddingModelInstalled &&
                vecInfo != null &&
                embInfo != null)
            ? vecInfo.sizeBytes + embInfo.sizeBytes
            : vecInfo?.sizeBytes;
        rows.add(
          _ModuleRow(
            key: ValueKey('settings-module-semantic-$lang'),
            title: l10n.semanticSearchTitle(label),
            description: l10n.semanticSearchDesc,
            sizeBytes: sizeBytes,
            isInstalled: semanticInstalled,
            isDownloading: state.activeModuleId == 'semantic:$lang',
            isBusy: state.activeModuleId != null,
            receivedBytes: state.moduleReceivedBytes,
            totalBytes: state.moduleTotalBytes,
            onInstall: canInstallSemantic
                ? () => unawaited(cubit.installSemanticSearch(lang))
                : null,
            onRemove: () => unawaited(cubit.removeSemanticSearch(lang)),
          ),
        );
      }

      final ftsInfo = modules?.fts;
      final ftsInstalled = state.ftsInstalledByLanguage[lang] ?? false;
      if (ftsInfo != null || ftsInstalled) {
        final id = ftsInfo?.file ?? '$lang.fts.db.gz';
        rows.add(
          _ModuleRow(
            key: ValueKey('settings-module-fts-$lang'),
            title: l10n.ftsIndexTitle(label),
            description: l10n.ftsSearchDesc,
            sizeBytes: ftsInfo?.sizeBytes,
            isInstalled: ftsInstalled,
            isDownloading: state.activeModuleId == id,
            isBusy: state.activeModuleId != null,
            receivedBytes: state.moduleReceivedBytes,
            totalBytes: state.moduleTotalBytes,
            onInstall: ftsInfo == null
                ? null
                : () => unawaited(cubit.installFtsModule(lang)),
            onRemove: () => unawaited(cubit.removeFtsModule(lang)),
          ),
        );
      }
    }

    if (rows.isEmpty && state.moduleError == null) {
      return const SizedBox.shrink();
    }

    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.offlineSearchAndModules,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 10),
        if (state.moduleError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              key: const ValueKey('settings-module-error'),
              color: scheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  '${l10n.moduleDownloadFailed}: ${state.moduleError}',
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
            ),
          ),
        if (rows.isNotEmpty)
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var i = 0; i < rows.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  rows[i],
                ],
              ],
            ),
          ),
        const SizedBox(height: 28),
      ],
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
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: totalBytes > 0
                  ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
                  : null,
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
    final hasDeterminate = totalBytes > 0 && receivedBytes > 0;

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
            LinearProgressIndicator(
              value: hasDeterminate
                  ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
                  : null,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    hasDeterminate
                        ? SettingsView._formatProgress(
                            l10n,
                            receivedBytes,
                            totalBytes,
                          )
                        : downloadingLabel,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                TextButton(
                  key: ValueKey('settings-lang-cancel-$language'),
                  onPressed: onCancel,
                  child: Text(l10n.cancel),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
