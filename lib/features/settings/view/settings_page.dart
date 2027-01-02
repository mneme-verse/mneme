import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/app/view/app.dart' show StudyReminderSyncTrigger;
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/web_session_state.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/app/widgets/language_resource_tree.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/features/diagnostics/diagnostics_launcher.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart'
    show onboardingLanguages;
import 'package:mneme/features/reminders/study_reminder_config.dart';
import 'package:mneme/features/reminders/study_reminder_l10n.dart';
import 'package:mneme/features/reminders/study_reminder_service.dart';
import 'package:mneme/features/reminders/widgets/study_reminders_section.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/repository/poetry_repository.dart';
import 'package:mneme/resources/app_settings_launcher.dart';
import 'package:mneme/resources/corpus_archive_codec.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/external_url_launcher.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/search/semantic_search_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Public website URL linked from Settings → About.
const String mnemeWebsiteUrl = 'https://mneme-verse.github.io/';

/// Public privacy policy URL linked from Settings → About.
const String mnemePrivacyPolicyUrl = 'https://mneme-verse.github.io/privacy/';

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
    this.onOpenExternalUrl,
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
  final Future<bool> Function(String url)? onOpenExternalUrl;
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
    Future<bool> Function(String url)? onOpenExternalUrl,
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
        onOpenExternalUrl: onOpenExternalUrl,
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
    final extractingNotificationText = context.l10n.extractingArchive;
    return BlocProvider(
      create: (context) {
        final resources = context.read<ResourceRepository>()
          ..backgroundNotificationText = notificationText
          ..backgroundExtractionNotificationText = extractingNotificationText;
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
          downloadManager: _maybeRead<DownloadManagerCubit>(context),
          isWeb: isWeb,
        );
        unawaited(cubit.load());
        return cubit;
      },
      child: SettingsView(
        onToggleLanguage: onToggleLanguage,
        onOpenExternalUrl: onOpenExternalUrl,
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
    this.onOpenExternalUrl,
    this.isWeb = kIsWeb,
    this.platform,
    super.key,
  });

  final Future<void> Function(String language, {required bool enabled})?
  onToggleLanguage;
  final Future<bool> Function(String url)? onOpenExternalUrl;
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

class _SettingsViewState extends State<SettingsView>
    with WidgetsBindingObserver {
  static const _busyReason = 'settings_download';
  static final RegExp _whitespacePattern = RegExp(r'\s+');

  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  WebSessionController? _webSession;
  Object? _routeToken;
  bool _reminderPermissionDenied = false;
  bool _exactAlarmsAllowed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _webSession = maybeReadWebSession(context);
    _routeToken = _webSession?.registerRoute(const SavedSettingsRoute());
    unawaited(_refreshReminderPermission());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshReminderPermission());
    }
  }

  StudyReminderService? _maybeReadReminderService(BuildContext context) {
    try {
      return context.read<StudyReminderService>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  StudyReminderSyncTrigger? _maybeReadReminderSync(BuildContext context) {
    try {
      return context.read<StudyReminderSyncTrigger>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  Future<void> _refreshReminderPermission() async {
    if (!canUseStudyReminders(isWeb: widget.isWeb, platform: widget.platform)) {
      return;
    }
    final service = _maybeReadReminderService(context);
    if (service == null) return;
    final prefs = _maybeReadPrefs(context);
    final enabled = await service.areNotificationsEnabled();
    final exactAllowed = await service.canScheduleExactAlarms();
    final wantEnabled = prefs?.state.studyReminders.enabled ?? false;
    if (!mounted) return;
    setState(() {
      _reminderPermissionDenied = wantEnabled && !enabled;
      _exactAlarmsAllowed = exactAllowed;
    });
  }

  Future<void> _requestExactAlarms(BuildContext context) async {
    final service = _maybeReadReminderService(context);
    final syncTrigger = _maybeReadReminderSync(context);
    if (service == null) return;
    final allowed = await service.requestExactAlarmsPermission();
    if (!mounted) return;
    setState(() => _exactAlarmsAllowed = allowed);
    syncTrigger?.sync();
  }

  Future<void> _sendTestReminder(BuildContext context) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final service = _maybeReadReminderService(context);
    if (service == null) return;
    var enabled = await service.areNotificationsEnabled();
    if (!enabled) {
      enabled = await service.requestPermission();
    }
    if (!mounted) return;
    if (!enabled) {
      setState(() => _reminderPermissionDenied = true);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text(l10n.studyRemindersTestFailedSnack)),
        );
      return;
    }
    final sent = await service.sendTestNotification(
      strings: studyReminderStringsFromL10n(l10n),
      body: l10n.studyRemindersTestBody,
    );
    if (!mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            sent
                ? l10n.studyRemindersTestSentSnack
                : l10n.studyRemindersTestFailedSnack,
          ),
        ),
      );
  }

  Future<void> _toggleReminders(
    BuildContext context,
    AppPreferencesCubit prefsCubit,
    bool enabled,
  ) async {
    final l10n = context.l10n;
    final messenger = ScaffoldMessenger.of(context);
    final service = _maybeReadReminderService(context);
    final current = prefsCubit.state.studyReminders;
    if (!enabled) {
      setState(() => _reminderPermissionDenied = false);
      await prefsCubit.setStudyReminders(current.copyWith(enabled: false));
      return;
    }
    var granted = true;
    if (service != null) {
      granted = await service.requestPermission();
    }
    if (!mounted) return;
    if (!granted) {
      setState(() => _reminderPermissionDenied = true);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(l10n.studyRemindersPermissionDenied),
            action:
                canOpenAppSettings(
                  isWeb: widget.isWeb,
                  platform: widget.platform,
                )
                ? SnackBarAction(
                    label: l10n.openAppSettings,
                    onPressed: () => unawaited(
                      openSystemAppSettings(
                        isWeb: widget.isWeb,
                        platform: widget.platform,
                      ),
                    ),
                  )
                : null,
          ),
        );
      return;
    }
    final exactAllowed =
        service == null || await service.canScheduleExactAlarms();
    if (!mounted) return;
    setState(() {
      _reminderPermissionDenied = false;
      _exactAlarmsAllowed = exactAllowed;
    });
    await prefsCubit.setStudyReminders(
      current.copyWith(enabled: true, promptDismissed: true),
    );
    if (!mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(l10n.studyRemindersEnabledSnack)),
      );
  }

  Future<void> _pickReminderTime(
    BuildContext context,
    AppPreferencesCubit prefsCubit,
  ) async {
    final current = prefsCubit.state.studyReminders;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
    );
    if (picked == null || !mounted) return;
    await prefsCubit.setStudyReminders(
      current.copyWith(hour: picked.hour, minute: picked.minute),
    );
  }

  Future<void> _toggleReminderWeekday(
    AppPreferencesCubit prefsCubit,
    int day,
  ) async {
    final current = prefsCubit.state.studyReminders;
    final next = Set<int>.of(current.weekdays);
    if (next.contains(day)) {
      if (next.length <= 1) return;
      next.remove(day);
    } else {
      next.add(day);
    }
    await prefsCubit.setStudyReminders(current.copyWith(weekdays: next));
  }

  void _openDiagnostics(
    BuildContext context,
    SettingsState state,
  ) {
    final activeLangs = state.languages;
    final modules = <String, List<String>>{};
    for (final lang in activeLangs) {
      final list = <String>[
        if (state.installedLanguages[lang] ?? true) 'catalog',
        if (state.ftsInstalledByLanguage[lang] ?? false) 'fts',
        if (state.embeddingModelInstalled &&
            (state.vectorsInstalledByLanguage[lang] ?? false))
          'semantic',
      ];
      modules[lang] = list;
    }
    final installedModels = <String>[
      for (final m in state.models)
        if (m.isInstalled) m.resource.id,
    ];
    Navigator.of(context).push(
      buildDiagnosticsRoute(
        context,
        activeLanguages: activeLangs,
        installedModulesByLanguage: modules,
        selectedSpeechModelsByLanguage: state.selectedModelIdsByLanguage,
        installedSpeechModels: installedModels,
        activeLanguage: state.language,
        activeModelId: state.selectedModelId,
        onOpenExternalUrl: widget.onOpenExternalUrl,
        isWeb: widget.isWeb,
        platform: widget.platform,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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

  Future<void> _openExternalLink(BuildContext context, String url) async {
    final launcher = widget.onOpenExternalUrl ?? openExternalUrl;
    final opened = await launcher(url);
    if (opened || !context.mounted) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.l10n.linkCopied)));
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
      final studyItems = <Widget>[];
      if (_matchesSearch([
        studyTitle,
        l10n.dailyNewChunksSetting,
        l10n.dailyNewChunksHint,
      ])) {
        studyItems.add(
          Padding(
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
        );
      }
      if (canUseStudyReminders(
            isWeb: widget.isWeb,
            platform: widget.platform,
          ) &&
          _matchesSearch([
            studyTitle,
            l10n.studyRemindersTitle,
            l10n.studyRemindersSubtitle,
            l10n.studyRemindersTimeLabel,
            l10n.studyRemindersDaysLabel,
            'reminders',
            'notifications',
            'напоминания',
            'уведомления',
          ])) {
        final reminderService = _maybeReadReminderService(context);
        Widget buildSection(StudyReminderStatus status) {
          final next = status.nextScheduledAt;
          final String? statusText;
          if (!prefsState.studyReminders.enabled || !status.hasSynced) {
            statusText = null;
          } else if (next != null) {
            final matL10n = MaterialLocalizations.of(context);
            final dateLabel = matL10n.formatShortMonthDay(next);
            final timeLabel = matL10n.formatTimeOfDay(
              TimeOfDay.fromDateTime(next),
            );
            statusText = l10n.studyRemindersNextScheduled(
              '$dateLabel, $timeLabel',
            );
          } else {
            statusText = l10n.studyRemindersNoneDue;
          }
          return StudyRemindersSection(
            title: l10n.studyRemindersTitle,
            subtitle: l10n.studyRemindersSubtitle,
            timeLabel: l10n.studyRemindersTimeLabel,
            daysLabel: l10n.studyRemindersDaysLabel,
            weekdayLabels: reminderWeekdayLabelsFromL10n(l10n),
            permissionDeniedText: l10n.studyRemindersPermissionDenied,
            openSettingsLabel: l10n.openAppSettings,
            atLeastOneDayHint: l10n.studyRemindersAtLeastOneDay,
            config: prefsState.studyReminders,
            permissionDenied: _reminderPermissionDenied,
            scheduleStatusText: statusText,
            exactAlarmsAllowed: _exactAlarmsAllowed,
            exactAlarmHintText: l10n.studyRemindersExactAlarmHint,
            exactAlarmButtonLabel: l10n.studyRemindersAllowExactButton,
            onRequestExactAlarms: reminderService != null
                ? () => unawaited(_requestExactAlarms(context))
                : null,
            testNotificationLabel: l10n.studyRemindersTestButton,
            onSendTestNotification: reminderService != null
                ? () => unawaited(_sendTestReminder(context))
                : null,
            onToggle: (enabled) =>
                unawaited(_toggleReminders(context, prefsCubit, enabled)),
            onPickTime: () => unawaited(_pickReminderTime(context, prefsCubit)),
            onToggleWeekday: (day) =>
                unawaited(_toggleReminderWeekday(prefsCubit, day)),
            onOpenSystemSettings: () => unawaited(
              openSystemAppSettings(
                isWeb: widget.isWeb,
                platform: widget.platform,
              ),
            ),
          );
        }

        studyItems.add(
          reminderService != null
              ? ValueListenableBuilder<StudyReminderStatus>(
                  valueListenable: reminderService.status,
                  builder: (_, status, _) => buildSection(status),
                )
              : buildSection(const StudyReminderStatus()),
        );
      }
      if (studyItems.isNotEmpty) {
        sections.addAll([
          _SettingsSectionHeader(
            icon: Icons.school_outlined,
            title: studyTitle,
          ),
          _cardWithDividers(studyItems),
        ]);
      }
    }

    // 3. Library & offline data
    final offlineTitle = l10n.settingsSectionOfflineData;
    final offlineItems = <Widget>[];
    final dlManager = maybeReadDownloadManager(context);
    final dlState = dlManager?.state;
    final embInfo = state.manifest?.embeddingModel;
    final showOfflineHeader = _matchesSearch([
      offlineTitle,
      l10n.corpusLanguages,
      l10n.corpusLanguagesHint,
      l10n.languageEnglish,
      l10n.languageRussian,
      l10n.offlineSearchAndModules,
      l10n.ftsSearchDesc,
      l10n.semanticSearchDesc,
    ]);
    final hasOfflineModuleData =
        state.ftsInstalledByLanguage.values.any((v) => v) ||
        state.vectorsInstalledByLanguage.values.any((v) => v) ||
        state.activeModules.isNotEmpty ||
        state.moduleErrors.isNotEmpty;
    if (showOfflineHeader &&
        (widget.onToggleLanguage != null ||
            state.manifest != null ||
            hasOfflineModuleData)) {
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
        final pack = state.manifest?.packs[lang];
        final catalogBytes =
            pack?.modules?.catalog?.sizeBytes ??
            fallbackCatalogPackBytes[lang] ??
            defaultFallbackCorpusPackBytes;
        final catalogTask = dlState?.taskFor(
          DownloadManagerCubit.catalogTaskId(lang),
        );
        final isLegacyFull = cubit.hasLegacyFullCorpus(lang);
        final modules = <ManagedModuleRowData>[];

        if (isInstalled && isActive) {
          final ftsInfo = pack?.modules?.fts;
          final ftsInstalled = state.ftsInstalledByLanguage[lang] ?? false;
          if (ftsInfo != null || ftsInstalled || isLegacyFull) {
            final candidates = [
              ?ftsInfo?.file,
              ...ftsPackCandidates(lang),
            ];
            final ftsId = candidates.firstWhere(
              (id) =>
                  state.activeModules.containsKey(id) ||
                  state.moduleErrors.containsKey(id),
              orElse: () => ftsInfo?.file ?? '$lang.fts.db.gz',
            );
            final task =
                dlState?.taskFor(DownloadManagerCubit.ftsTaskId(lang)) ??
                dlState?.taskFor(ftsId);
            final progress = state.activeModules[ftsId];
            final err = task?.isFailed == true
                ? task!.error
                : state.moduleErrors[ftsId];
            modules.add(
              ManagedModuleRowData(
                key: ValueKey('settings-module-fts-$lang'),
                title: l10n.ftsIndexTitle(label),
                description: l10n.ftsSearchDesc,
                sizeBytes: ftsInfo?.sizeBytes ?? fallbackFtsPackBytes[lang],
                isInstalled: ftsInstalled,
                includedInCorpus: isLegacyFull && !ftsInstalled,
                isDownloading:
                    task?.isDownloading ??
                    (progress != null &&
                        progress.phase == ResourcePhase.downloading &&
                        task?.isQueued != true),
                isExtracting:
                    task?.isExtracting ??
                    (progress?.phase == ResourcePhase.extracting),
                isPreparing:
                    task?.isPreparing ??
                    (progress?.phase == ResourcePhase.preparing),
                isQueued: task?.isQueued ?? false,
                isBusy: task?.isActive ?? progress != null,
                receivedBytes:
                    task?.receivedBytes ?? progress?.receivedBytes ?? 0,
                totalBytes: task?.totalBytes ?? progress?.totalBytes ?? 0,
                error: err,
                onInstall: ftsInfo == null
                    ? null
                    : () => unawaited(cubit.installFtsModule(lang)),
                onRemove: () => unawaited(cubit.removeFtsModule(lang)),
                onCancel: () => cubit.cancelModuleDownload(ftsId),
                onRetry: ftsInfo == null
                    ? null
                    : () => unawaited(cubit.installFtsModule(lang)),
                cancelKey: ValueKey('settings-module-cancel-fts-$lang'),
                retryKey: ValueKey('settings-module-retry-fts-$lang'),
              ),
            );
          }

          final vecInfo = pack?.modules?.vectors;
          final vecInstalled = state.vectorsInstalledByLanguage[lang] ?? false;
          final semanticInstalled =
              state.embeddingModelInstalled && vecInstalled;
          final canInstallSemantic =
              vecInfo != null &&
              (embInfo != null || state.embeddingModelInstalled);
          if (canInstallSemantic || vecInstalled || semanticInstalled) {
            final semKey = DownloadManagerCubit.semanticTaskId(lang);
            final task = dlState?.taskFor(semKey);
            final progress = state.activeModules[semKey];
            final err = task?.isFailed == true
                ? task!.error
                : state.moduleErrors[semKey];
            final sizeBytes =
                (!semanticInstalled &&
                    !state.embeddingModelInstalled &&
                    vecInfo != null &&
                    embInfo != null)
                ? vecInfo.sizeBytes + embInfo.sizeBytes
                : vecInfo?.sizeBytes;
            modules.add(
              ManagedModuleRowData(
                key: ValueKey('settings-module-semantic-$lang'),
                title: l10n.semanticSearchTitle(label),
                description: l10n.semanticSearchDesc,
                sizeBytes: sizeBytes,
                isInstalled: semanticInstalled,
                isDownloading:
                    task?.isDownloading ??
                    (progress != null &&
                        progress.phase == ResourcePhase.downloading &&
                        task?.isQueued != true),
                isExtracting:
                    task?.isExtracting ??
                    (progress?.phase == ResourcePhase.extracting),
                isPreparing:
                    task?.isPreparing ??
                    (progress?.phase == ResourcePhase.preparing),
                isQueued: task?.isQueued ?? false,
                isBusy: task?.isActive ?? progress != null,
                receivedBytes:
                    task?.receivedBytes ?? progress?.receivedBytes ?? 0,
                totalBytes: task?.totalBytes ?? progress?.totalBytes ?? 0,
                error: err,
                onInstall: canInstallSemantic
                    ? () => unawaited(cubit.installSemanticSearch(lang))
                    : null,
                onRemove: () => unawaited(cubit.removeSemanticSearch(lang)),
                onCancel: () => cubit.cancelModuleDownload(semKey),
                onRetry: canInstallSemantic
                    ? () => unawaited(cubit.installSemanticSearch(lang))
                    : null,
                cancelKey: ValueKey('settings-module-cancel-semantic-$lang'),
                retryKey: ValueKey('settings-module-retry-semantic-$lang'),
              ),
            );
          }
        }

        offlineItems.add(
          LanguageResourceTreeCard.management(
            key: ValueKey('settings-lang-$lang'),
            language: lang,
            label: label,
            isInstalled: isInstalled,
            isActive: isActive,
            catalogBytes: catalogBytes,
            isCatalogBusy:
                catalogTask?.isActive ?? (state.installingLanguage == lang),
            isCatalogDownloading:
                catalogTask?.isDownloading ??
                (state.installingLanguage == lang &&
                    state.languagePhase == ResourcePhase.downloading),
            isCatalogExtracting:
                catalogTask?.isExtracting ??
                (state.installingLanguage == lang &&
                    state.languagePhase == ResourcePhase.extracting),
            isCatalogPreparing:
                catalogTask?.isPreparing ??
                (state.installingLanguage == lang &&
                    state.languagePhase == ResourcePhase.preparing),
            isCatalogQueued: catalogTask?.isQueued ?? false,
            catalogReceivedBytes:
                catalogTask?.receivedBytes ?? state.languageReceivedBytes,
            catalogTotalBytes:
                catalogTask?.totalBytes ?? state.languageTotalBytes,
            catalogError: catalogTask?.isFailed == true
                ? catalogTask!.error
                : null,
            onInstallCatalog: widget.onToggleLanguage == null
                ? null
                : () => unawaited(_toggleLanguage(context, state, lang, true)),
            onCancelCatalog: () => cubit.cancelLanguageInstall(lang),
            onRetryCatalog: widget.onToggleLanguage == null
                ? null
                : () => unawaited(_toggleLanguage(context, state, lang, true)),
            onToggleActive: widget.onToggleLanguage == null
                ? null
                : (checked) =>
                      unawaited(_toggleLanguage(context, state, lang, checked)),
            managedModules: modules,
            poemStats: state.poemDownloadStats[lang],
            hasLegacyFullCorpus: isLegacyFull,
          ),
        );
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

    final showModuleError =
        state.moduleError != null &&
        dlManager == null &&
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
              platform: widget.platform,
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
              onRetry: cubit.lastFailedSpeechModelId == null
                  ? null
                  : () => unawaited(
                      cubit.selectModel(
                        cubit.lastFailedSpeechModelId!,
                        language: cubit.lastFailedSpeechModelLanguage,
                      ),
                    ),
              retryKey: const ValueKey('settings-speech-retry'),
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
    final aboutItems = <Widget>[];
    if (_matchesSearch([
      aboutTitle,
      l10n.diagnosticsSettingsAboutTitle,
      l10n.diagnosticsSettingsAboutSubtitle,
      'report',
      'feedback',
      'diagnostics',
      'microphone',
      'speech',
      'проблема',
      'отчёт',
      'диагностика',
      'микрофон',
      'речь',
    ])) {
      aboutItems.add(
        ListTile(
          key: const ValueKey('settings-report-problem'),
          leading: const Icon(Icons.troubleshoot_outlined),
          title: Text(l10n.diagnosticsSettingsAboutTitle),
          subtitle: Text(l10n.diagnosticsSettingsAboutSubtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _openDiagnostics(context, state),
        ),
      );
    }
    if (_matchesSearch([
      aboutTitle,
      l10n.websiteTitle,
      'website',
      'сайт',
      mnemeWebsiteUrl,
    ])) {
      aboutItems.add(
        ListTile(
          key: const ValueKey('settings-website-link'),
          leading: const Icon(Icons.public_outlined),
          title: Text(l10n.websiteTitle),
          subtitle: const Text(mnemeWebsiteUrl),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () => unawaited(_openExternalLink(context, mnemeWebsiteUrl)),
        ),
      );
    }
    if (_matchesSearch([
      aboutTitle,
      l10n.privacyPolicyTitle,
      'privacy',
      'конфиденциальность',
      mnemePrivacyPolicyUrl,
    ])) {
      aboutItems.add(
        ListTile(
          key: const ValueKey('settings-privacy-policy-link'),
          leading: const Icon(Icons.privacy_tip_outlined),
          title: Text(l10n.privacyPolicyTitle),
          subtitle: const Text(mnemePrivacyPolicyUrl),
          trailing: const Icon(Icons.open_in_new, size: 18),
          onTap: () =>
              unawaited(_openExternalLink(context, mnemePrivacyPolicyUrl)),
        ),
      );
    }
    if (_matchesSearch([
      aboutTitle,
      l10n.dataSourcesTitle,
      l10n.dataSourcesPoeTree,
      l10n.dataSourcesRussianWikisource,
      l10n.dataSourcesEnglishWikisource,
      l10n.dataSourcesLicenseNote,
    ])) {
      aboutItems.add(
        Padding(
          key: const ValueKey('settings-data-sources'),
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
      );
    }
    if (aboutItems.isNotEmpty) {
      sections.addAll([
        _SettingsSectionHeader(icon: Icons.info_outline, title: aboutTitle),
        _cardWithDividers(aboutItems),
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
      appBar: AppBar(
        title: Text(l10n.settings),
        actions: const [DownloadsActionButton()],
      ),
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
    this.platform,
    this.onDelete,
  });

  final SpeechModelOption option;
  final String selectedModelId;
  final bool isWeb;
  final TargetPlatform? platform;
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
    final vad = requiredVadModelFor(id);
    final modelBytes = option.resource.sizeBytes + (vad?.sizeBytes ?? 0);
    final showWifiHint =
        !isWeb &&
        !option.isInstalled &&
        isMobilePlatform(isWeb: isWeb, platform: platform) &&
        roundedDownloadMb(modelBytes) >= 200;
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
                        if (showWifiHint) ...[
                          const SizedBox(height: 2),
                          Text(
                            l10n.wifiRecommended,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (!isWeb && !option.isInstalled && !isThisDownloading)
                    FilledButton.tonal(
                      onPressed: isAnyDownloading ? null : onSelect,
                      child: Text(l10n.downloadAction),
                    )
                  else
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
                  compact: true,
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

class _DownloadErrorCard extends StatelessWidget {
  const _DownloadErrorCard({
    required this.title,
    required this.error,
    this.onRetry,
    this.retryKey,
    super.key,
  });

  final String title;
  final Object error;
  final VoidCallback? onRetry;
  final Key? retryKey;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final icon = downloadErrorIcon(error);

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
                  if (onRetry != null) ...[
                    const SizedBox(height: 6),
                    TextButton.icon(
                      key: retryKey,
                      style: TextButton.styleFrom(
                        foregroundColor: scheme.onErrorContainer,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: onRetry,
                      icon: const Icon(Icons.refresh, size: 16),
                      label: Text(l10n.retry),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
