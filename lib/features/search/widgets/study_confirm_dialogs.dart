import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';

/// Shows the confirmation dialog for removing a single chunk from study.
Future<bool> confirmRemoveChunkFromStudy(BuildContext context) async {
  final l10n = context.l10n;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.removeChunkFromStudyTitle),
      content: Text(l10n.removeChunkFromStudyBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(dialogContext).colorScheme.error,
            foregroundColor: Theme.of(dialogContext).colorScheme.onError,
          ),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.remove),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Shows the confirmation dialog for removing an entire poem from study.
Future<bool> confirmRemovePoemFromStudy(BuildContext context) async {
  final l10n = context.l10n;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(l10n.removeFromStudyTitle),
      content: Text(l10n.removeFromStudyBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(dialogContext).colorScheme.error,
            foregroundColor: Theme.of(dialogContext).colorScheme.onError,
          ),
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.remove),
        ),
      ],
    ),
  );
  return confirmed == true;
}
