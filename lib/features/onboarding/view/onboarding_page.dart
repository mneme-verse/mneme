import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/download_error_formatter.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/widgets/download_progress_bar.dart';
import 'package:mneme/app/widgets/downloads_sheet.dart';
import 'package:mneme/app/widgets/language_resource_tree.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/download_manager_cubit.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

class OnboardingPage extends StatelessWidget {
  const OnboardingPage({
    required this.resources,
    required this.manifestClient,
    this.prepareCorpusDatabase,
    this.speechModel,
    this.onCompleted,
    this.onLanguagesCompleted,
    this.isWeb = kIsWeb,
    super.key,
  });

  final ResourceRepository resources;
  final CorpusManifestClient manifestClient;
  final Future<void> Function(String language)? prepareCorpusDatabase;
  final LockedResource? speechModel;
  final void Function(String language)? onCompleted;
  final void Function(List<String> languages)? onLanguagesCompleted;
  final bool isWeb;

  static Route<void> route({
    required ResourceRepository resources,
    required CorpusManifestClient manifestClient,
    Future<void> Function(String language)? prepareCorpusDatabase,
    LockedResource? speechModel,
    void Function(String language)? onCompleted,
    void Function(List<String> languages)? onLanguagesCompleted,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => OnboardingPage(
        resources: resources,
        manifestClient: manifestClient,
        prepareCorpusDatabase: prepareCorpusDatabase,
        speechModel: speechModel,
        onCompleted: onCompleted,
        onLanguagesCompleted: onLanguagesCompleted,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final effectiveIsWeb =
        isWeb || speechModel?.id == webSpeechModelResource.id;
    final initialLanguages = defaultOnboardingLanguagesForLocale(
      Localizations.maybeLocaleOf(context)?.languageCode,
    );
    return BlocProvider(
      create: (_) {
        final cubit = OnboardingCubit(
          resources: resources,
          manifestClient: manifestClient,
          prepareCorpusDatabase: prepareCorpusDatabase,
          speechModel: speechModel,
          initialSelectedLanguages: initialLanguages,
          isWeb: effectiveIsWeb,
        );
        unawaited(cubit.loadCorpusSizes());
        return cubit;
      },
      child: OnboardingView(
        onCompleted: onCompleted,
        onLanguagesCompleted: onLanguagesCompleted,
        isWeb: effectiveIsWeb,
      ),
    );
  }
}

class OnboardingView extends StatefulWidget {
  const OnboardingView({
    this.onCompleted,
    this.onLanguagesCompleted,
    this.isWeb = kIsWeb,
    super.key,
  });

  final void Function(String language)? onCompleted;
  final void Function(List<String> languages)? onLanguagesCompleted;
  final bool isWeb;

  @override
  State<OnboardingView> createState() => _OnboardingViewState();
}

class _OnboardingViewState extends State<OnboardingView> {
  static const _busyReason = 'onboarding_download';
  WebSessionController? _webSession;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _webSession = maybeReadWebSession(context);
  }

  @override
  void dispose() {
    _webSession?.setBusy(_busyReason, busy: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return BlocConsumer<OnboardingCubit, OnboardingState>(
      listener: (context, state) {
        _webSession?.setBusy(
          _busyReason,
          busy: state.phase == OnboardingPhase.installing,
        );
        if (state.phase == OnboardingPhase.completed) {
          if (state.installedLanguages.isNotEmpty) {
            maybeReadDownloadManager(context)?.enqueueOnboardingModules(
              state.selections,
              isWeb: widget.isWeb,
            );
          }
          if (widget.onLanguagesCompleted != null) {
            widget.onLanguagesCompleted!(state.installedLanguages);
          } else if (state.language != null) {
            widget.onCompleted?.call(state.language!);
          }
        }
      },
      builder: (context, state) {
        return Scaffold(
          backgroundColor: scheme.surface,
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Card(
                    semanticContainer: false,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: switch (state.phase) {
                        OnboardingPhase.languageSelection => _LanguageSelector(
                          state: state,
                          isWeb: widget.isWeb,
                        ),
                        OnboardingPhase.installing => _InstallProgress(
                          state: state,
                        ),
                        OnboardingPhase.failed => _InstallFailure(state: state),
                        OnboardingPhase.completed => const Padding(
                          padding: EdgeInsets.symmetric(vertical: 48),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LanguageSelector extends StatelessWidget {
  const _LanguageSelector({required this.state, required this.isWeb});

  final OnboardingState state;
  final bool isWeb;

  AppPreferencesCubit? _maybeReadPrefs(BuildContext context) {
    try {
      return context.read<AppPreferencesCubit>();
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final cubit = context.read<OnboardingCubit>();
    final prefsCubit = _maybeReadPrefs(context);
    final selected = state.selectedLanguages;
    final estimate = estimateLanguageSelectionBytes(
      selections: state.selections.isNotEmpty
          ? state.selections
          : {
              for (final lang in onboardingLanguages)
                lang: LanguageDownloadSelection(
                  enabled: selected.contains(lang),
                ),
            },
      catalogPackBytes: state.catalogPackBytes,
      ftsPackBytes: state.ftsPackBytes,
      vectorPackBytes: state.vectorPackBytes,
      embeddingModelBytes: state.embeddingModelBytes,
      isWeb: isWeb,
    );
    final embBytes = state.embeddingModelBytes ?? fallbackEmbeddingModelBytes;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const MnemeLogo(size: 38),
              const SizedBox(width: 10),
              Text(
                l10n.appTitle,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        if (prefsCubit != null) ...[
          const SizedBox(height: 16),
          BlocBuilder<AppPreferencesCubit, AppPreferencesState>(
            bloc: prefsCubit,
            builder: (context, prefsState) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
        ],
        const SizedBox(height: 16),
        Text(
          l10n.selectLanguage,
          style: theme.textTheme.titleLarge,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 6),
        Text(
          l10n.onboardingSubtitle,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 14),
        for (final language in onboardingLanguages) ...[
          LanguageResourceTreeCard.selection(
            key: ValueKey('onboarding-lang-$language'),
            language: language,
            label: language == 'ru'
                ? l10n.languageRussian
                : l10n.languageEnglish,
            selection: state.selectionFor(language),
            catalogBytes: catalogBytesFor(
              language,
              catalogPackBytes: state.catalogPackBytes,
            ),
            ftsBytes: ftsBytesFor(
              language,
              ftsPackBytes: state.ftsPackBytes,
            ),
            semanticBytes:
                vectorBytesFor(
                  language,
                  vectorPackBytes: state.vectorPackBytes,
                ) +
                (language == selected.firstOrNull || selected.isEmpty
                    ? embBytes
                    : 0),
            speechBytes: speechModelBytesFor(language),
            isWeb: isWeb,
            onToggleLanguage: (_) => cubit.toggleLanguage(language),
            onToggleModule: ({fts, semantic, speechModel}) =>
                cubit.toggleModule(
                  language,
                  fts: fts,
                  semantic: semantic,
                  speechModel: speechModel,
                ),
          ),
          const SizedBox(height: 8),
        ],
        if (state.isCellular && !isWeb) ...[
          const SizedBox(height: 4),
          _InfoBanner(
            key: const ValueKey('onboarding-cellular-note'),
            icon: Icons.signal_cellular_alt,
            text: l10n.onboardingCellularNote,
          ),
        ],
        if (isWeb) ...[
          const SizedBox(height: 4),
          _InfoBanner(
            icon: Icons.info_outline,
            text: l10n.webSpeechDownloadNote,
          ),
        ],
        const SizedBox(height: 14),
        FilledButton(
          key: const ValueKey('onboarding-continue-button'),
          onPressed: selected.isEmpty
              ? () => cubit.skipCorpusDownload().ignore()
              : () {
                  cubit
                    ..corpusNotificationText = l10n.installingCorpus
                    ..modelNotificationText = l10n.installingModel
                    ..extractingNotificationText = l10n.extractingArchive;
                  cubit.installLanguages(selected).ignore();
                },
          child: Text(
            selected.isEmpty
                ? l10n.onboardingSkipNoLanguages
                : l10n.continueWithCount(selected.length),
          ),
        ),
        const SizedBox(height: 10),
        if (selected.isNotEmpty)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                estimate.backgroundBytes > 0
                    ? l10n.onboardingInstantAndBackground(
                        estimate.immediateMb,
                        estimate.backgroundMb,
                      )
                    : l10n.onboardingCatalogOnlySummary(estimate.immediateMb),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
              if (!isWeb && estimate.totalMb >= 200)
                Text(
                  '· ${l10n.wifiRecommended}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        const SizedBox(height: 6),
        TextButton(
          key: const ValueKey('onboarding-skip-button'),
          onPressed: () => cubit.skipCorpusDownload().ignore(),
          child: Text(l10n.skipAddOwnWorks),
        ),
      ],
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({required this.icon, required this.text, super.key});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Formats an onboarding installation [error] into a concise localized message
/// instead of exposing raw exception strings or stack details.
String formatOnboardingError(AppLocalizations l10n, Object? error) =>
    formatDownloadError(l10n, error);

class _InstallProgress extends StatelessWidget {
  const _InstallProgress({required this.state});

  final OnboardingState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final isExtracting = state.resourcePhase == ResourcePhase.extracting;
    final isPreparing = state.resourcePhase == ResourcePhase.preparing;
    final label = (isExtracting || isPreparing)
        ? null
        : (state.resource == OnboardingResource.speechModel
              ? l10n.installingModel
              : l10n.installingCorpus);
    final showStep = state.totalSteps > 1 && state.currentStep > 0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const MnemeLogo(size: 40),
        const SizedBox(height: 16),
        Text(
          l10n.installingResources,
          style: theme.textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        if (showStep) ...[
          const SizedBox(height: 6),
          Text(
            l10n.onboardingStepProgress(state.currentStep, state.totalSteps),
            key: const ValueKey('onboarding-step-progress'),
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 24),
        DownloadProgressBar(
          label: label,
          receivedBytes: state.receivedBytes,
          totalBytes: state.totalBytes,
          isExtracting: isExtracting,
          isPreparing: isPreparing,
          onCancel: context.read<OnboardingCubit>().cancel,
          centered: true,
        ),
      ],
    );
  }
}

class _InstallFailure extends StatelessWidget {
  const _InstallFailure({required this.state});

  final OnboardingState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final cubit = context.read<OnboardingCubit>();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          downloadErrorIcon(state.error),
          size: 40,
          color: theme.colorScheme.error,
        ),
        const SizedBox(height: 12),
        Text(
          l10n.installationFailed,
          style: theme.textTheme.headlineSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 12),
        Text(
          formatOnboardingError(l10n, state.error),
          key: const ValueKey('onboarding-error-message'),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: () {
            final langs = state.selectedLanguages.isNotEmpty
                ? state.selectedLanguages
                : [?state.language];
            if (langs.isNotEmpty) {
              cubit
                ..corpusNotificationText = l10n.installingCorpus
                ..modelNotificationText = l10n.installingModel
                ..extractingNotificationText = l10n.extractingArchive;
              cubit.installLanguages(langs).ignore();
            }
          },
          child: Text(l10n.retry),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: cubit.resetToLanguageSelection,
          child: Text(l10n.chooseDifferentLanguage),
        ),
      ],
    );
  }
}
