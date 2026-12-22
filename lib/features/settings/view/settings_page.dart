import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/settings/cubit/settings_cubit.dart';
import 'package:mneme/l10n/l10n.dart';
import 'package:mneme/resources/resource_locks.dart';
import 'package:mneme/resources/resource_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Settings screen allowing the user to switch between speech recognition
/// models (e.g. GigaAM v4 / Nemotron 3.5 and tinyasr).
class SettingsPage extends StatelessWidget {
  const SettingsPage({
    required this.language,
    this.initialModelId,
    this.prefs,
    this.onModelChanged,
    this.isWeb = kIsWeb,
    super.key,
  });

  final String language;
  final String? initialModelId;
  final SharedPreferences? prefs;
  final void Function(String modelId)? onModelChanged;
  final bool isWeb;

  static Route<void> route({
    required String language,
    String? initialModelId,
    SharedPreferences? prefs,
    void Function(String modelId)? onModelChanged,
    bool isWeb = kIsWeb,
  }) {
    return MaterialPageRoute<void>(
      builder: (_) => SettingsPage(
        language: language,
        initialModelId: initialModelId,
        prefs: prefs,
        onModelChanged: onModelChanged,
        isWeb: isWeb,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) {
        final cubit = SettingsCubit(
          language: language,
          resources: context.read<ResourceRepository>(),
          initialModelId: initialModelId,
          prefs: prefs,
          onModelChanged: onModelChanged,
          isWeb: isWeb,
        );
        unawaited(cubit.load());
        return cubit;
      },
      child: const SettingsView(),
    );
  }
}

/// Settings screen body; separated for testability.
class SettingsView extends StatelessWidget {
  const SettingsView({super.key});

  static const int _bytesPerMegabyte = 1024 * 1024;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.settings)),
      body: BlocBuilder<SettingsCubit, SettingsState>(
        builder: (context, state) {
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                l10n.speechModel,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              if (state.isWeb)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    l10n.webModelSwitchNote,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (state.error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Card(
                    color: Theme.of(context).colorScheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        '${l10n.speechModelDownloadFailed}: ${state.error}',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ),
                ),
              for (final option in state.models)
                _ModelOptionTile(
                  option: option,
                  selectedModelId: state.selectedModelId,
                  isWeb: state.isWeb,
                  downloadingModelId: state.downloadingModelId,
                  receivedBytes: state.receivedBytes,
                  totalBytes: state.totalBytes,
                  onSelect: () => unawaited(
                    context.read<SettingsCubit>().selectModel(
                      option.resource.id,
                    ),
                  ),
                  onCancel: () =>
                      context.read<SettingsCubit>().cancelDownload(),
                ),
            ],
          );
        },
      ),
    );
  }

  static String _modelTitle(
    AppLocalizations l10n,
    String id, {
    required bool isWeb,
  }) {
    return switch (id) {
      russianSpeechModelId => l10n.modelGigaAmName,
      defaultSpeechModelId =>
        isWeb ? l10n.modelSherpaZipformerEnName : l10n.modelNemotronName,
      tinyAsrEnRuUkModelId => l10n.modelTinyAsrName,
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
      defaultSpeechModelId =>
        isWeb ? l10n.modelSherpaZipformerEnDesc : l10n.modelNemotronDesc,
      tinyAsrEnRuUkModelId => l10n.modelTinyAsrDesc,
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

class _ModelOptionTile extends StatelessWidget {
  const _ModelOptionTile({
    required this.option,
    required this.selectedModelId,
    required this.isWeb,
    required this.downloadingModelId,
    required this.receivedBytes,
    required this.totalBytes,
    required this.onSelect,
    required this.onCancel,
  });

  final SpeechModelOption option;
  final String selectedModelId;
  final bool isWeb;
  final String? downloadingModelId;
  final int receivedBytes;
  final int totalBytes;
  final VoidCallback onSelect;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final id = option.resource.id;
    final isSelected = id == selectedModelId;
    final isThisDownloading = id == downloadingModelId;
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

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        key: ValueKey('speech-model-$id'),
        onTap: isAnyDownloading ? null : onSelect,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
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
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        if (desc.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            desc,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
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
                      style: Theme.of(context).textTheme.bodySmall,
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
    );
  }
}
