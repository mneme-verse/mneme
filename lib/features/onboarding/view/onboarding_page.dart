import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/app_preferences.dart';
import 'package:mneme/app/web_session_controller.dart';
import 'package:mneme/app/widgets/mneme_logo.dart';
import 'package:mneme/app/widgets/theme_style_picker.dart';
import 'package:mneme/features/onboarding/cubit/onboarding_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/corpus_manifest.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:mneme/resources/web_config.dart';

class OnboardingPage extends StatelessWidget {
  const OnboardingPage({
    required this.resources,
    required this.manifestClient,
    this.speechModel,
    this.onCompleted,
    this.onLanguagesCompleted,
    this.isWeb = kIsWeb,
    super.key,
  });

  final ResourceRepository resources;
  final CorpusManifestClient manifestClient;
  final LockedResource? speechModel;
  final void Function(String language)? onCompleted;
  final void Function(List<String> languages)? onLanguagesCompleted;
  final bool isWeb;

  static Route<void> route({
    required ResourceRepository resources,
    required CorpusManifestClient manifestClient,
    LockedResource? speechModel,
    void Function(String language)? onCompleted,
    void Function(List<String> languages)? onLanguagesCompleted,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => OnboardingPage(
        resources: resources,
        manifestClient: manifestClient,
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
                  constraints: const BoxConstraints(maxWidth: 440),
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

  String _languageSubtitle(AppLocalizations l10n, String language) {
    final corpusMb = state.fastStart
        ? ((state.catalogPackBytes[language] ??
                      fallbackCatalogPackBytes[language] ??
                      defaultFallbackCorpusPackBytes) /
                  (1024 * 1024))
              .round()
        : estimatedCorpusPackMbFor(
            language,
            corpusPackBytes: state.corpusPackBytes,
          );
    if (isWeb) {
      return state.fastStart
          ? l10n.onboardingCatalogSize(corpusMb)
          : l10n.onboardingCorpusSize(corpusMb);
    }
    if (state.deferSpeechModel) {
      return state.fastStart
          ? l10n.onboardingCatalogDeferred(corpusMb)
          : l10n.onboardingCorpusDeferred(corpusMb);
    }
    final model = speechModelForLanguage(language);
    final vad = requiredVadModelFor(model.id);
    final modelMb = ((model.sizeBytes + (vad?.sizeBytes ?? 0)) / (1024 * 1024))
        .round();
    final total = corpusMb + modelMb;
    return state.fastStart
        ? l10n.onboardingCatalogWithModel(corpusMb, modelMb, total)
        : l10n.onboardingCorpusWithModel(corpusMb, modelMb, total);
  }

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
    final totalMb = estimateOnboardingDownloadMb(
      languages: selected,
      fastStart: state.fastStart,
      deferSpeechModel: state.deferSpeechModel,
      corpusPackBytes: state.corpusPackBytes,
      catalogPackBytes: state.catalogPackBytes,
      isWeb: isWeb,
    );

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
          _LanguageCheckCard(
            key: ValueKey('onboarding-lang-$language'),
            label: language == 'ru'
                ? l10n.languageRussian
                : l10n.languageEnglish,
            subtitle: _languageSubtitle(l10n, language),
            selected: selected.contains(language),
            onChanged: (_) => cubit.toggleLanguage(language),
          ),
          const SizedBox(height: 8),
        ],
        if (state.catalogPackBytes.isNotEmpty)
          SwitchListTile(
            key: const ValueKey('onboarding-fast-start-switch'),
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            value: state.fastStart,
            onChanged: (value) => cubit.toggleFastStart(value: value),
            title: Text(
              l10n.fastStartTitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              l10n.fastStartDesc,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        if (!isWeb) ...[
          SwitchListTile(
            key: const ValueKey('onboarding-defer-speech-switch'),
            dense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            value: state.deferSpeechModel,
            onChanged: (value) => cubit.toggleDeferSpeechModel(value: value),
            title: Text(
              l10n.deferSpeechModelTitle,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Text(
              l10n.deferSpeechModelDesc,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ] else ...[
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.webSpeechDownloadNote,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 14),
        FilledButton(
          key: const ValueKey('onboarding-continue-button'),
          onPressed: selected.isEmpty
              ? null
              : () {
                  cubit
                    ..corpusNotificationText = l10n.installingCorpus
                    ..modelNotificationText = l10n.installingModel;
                  cubit.installLanguages(selected).ignore();
                },
          child: Text(
            selected.isEmpty
                ? l10n.selectLanguage
                : l10n.continueWithCount(selected.length),
          ),
        ),
        const SizedBox(height: 10),
        if (selected.isEmpty)
          Text(
            l10n.selectAtLeastOneLanguage,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            textAlign: TextAlign.center,
          )
        else
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Text(
                l10n.estimatedDownloadSize(totalMb),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (!isWeb && totalMb >= 200)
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

class _LanguageCheckCard extends StatelessWidget {
  const _LanguageCheckCard({
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.onChanged,
    super.key,
  });

  final String label;
  final String subtitle;
  final bool selected;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: selected
          ? scheme.secondaryContainer.withValues(alpha: 0.45)
          : scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? scheme.primary : scheme.outlineVariant,
          width: selected ? 1.5 : 1,
        ),
      ),
      child: CheckboxListTile(
        value: selected,
        onChanged: onChanged,
        dense: true,
        visualDensity: VisualDensity.compact,
        controlAffinity: ListTileControlAffinity.trailing,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        title: Text(
          label,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Formats an onboarding installation [error] into a concise localized message
/// instead of exposing raw exception strings or stack details.
String formatOnboardingError(AppLocalizations l10n, Object? error) {
  if (error is InstallCanceledException) return l10n.onboardingErrorCanceled;
  final raw = (error?.toString() ?? '').toLowerCase();
  if (raw.contains('cancel')) return l10n.onboardingErrorCanceled;
  if (raw.contains('timeout') || raw.contains('timed out')) {
    return l10n.onboardingErrorTimeout;
  }
  if (raw.contains('sha') ||
      raw.contains('checksum') ||
      raw.contains('integrity') ||
      raw.contains('mismatch') ||
      raw.contains('digest')) {
    return l10n.onboardingErrorChecksum;
  }
  if (raw.contains('socketexception') ||
      raw.contains('failed host lookup') ||
      raw.contains('network') ||
      raw.contains('connection') ||
      raw.contains('offline') ||
      raw.contains('clientexception')) {
    return l10n.onboardingErrorOffline;
  }
  return l10n.onboardingErrorGeneric;
}

class _InstallProgress extends StatelessWidget {
  const _InstallProgress({required this.state});

  final OnboardingState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final label = state.resource == OnboardingResource.speechModel
        ? l10n.installingModel
        : l10n.installingCorpus;
    final totalBytes = state.totalBytes > 0 ? state.totalBytes : 1;
    final progress = state.receivedBytes / totalBytes;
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
        Text(label, style: theme.textTheme.bodyLarge),
        const SizedBox(height: 16),
        LinearProgressIndicator(value: progress.clamp(0, 1)),
        const SizedBox(height: 12),
        Text(
          l10n.downloadProgress(
            (state.receivedBytes / (1024 * 1024)).round(),
            (state.totalBytes / (1024 * 1024)).round(),
          ),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 20),
        TextButton(
          onPressed: context.read<OnboardingCubit>().cancel,
          child: Text(l10n.cancel),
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
        Icon(Icons.error_outline, size: 40, color: theme.colorScheme.error),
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
                ..modelNotificationText = l10n.installingModel;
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
