import 'package:material_ui/material_ui.dart';
import 'package:mneme/app/theme/mneme_theme.dart';
import 'package:mneme/features/import/poem_block_editor.dart';
import 'package:mneme/features/import/user_poem_utils.dart';
import 'package:mneme/l10n/l10n.dart';

/// Overflow actions available on a block card in [PoemBlockEditorView].
enum BlockMenuAction {
  mergePrevious,
  mergeNext,
  trimAbove,
  trimBelow,
}

/// Interactive block item pairing a stable widget key ID with its text
/// controller.
class EditablePoemBlock {
  EditablePoemBlock({required this.id, required String text})
    : controller = TextEditingController(text: text);

  final int id;
  final TextEditingController controller;

  String get text => controller.text;

  int? get cursorOffset {
    final selection = controller.selection;
    if (!selection.isValid || !selection.isCollapsed) return null;
    return selection.baseOffset;
  }

  void dispose() => controller.dispose();
}

/// Renders inline-editable stanza/chunk blocks with split, delete, merge, trim,
/// add-between/bottom actions, edit-mode FSRS badges, and a collapsible drawer
/// of recoverable low-confidence blocks filtered during URL import.
class PoemBlockEditorView extends StatelessWidget {
  const PoemBlockEditorView({
    required this.blocks,
    required this.badges,
    required this.hiddenBlocks,
    required this.hiddenExpanded,
    required this.onToggleHidden,
    required this.onRestoreHidden,
    required this.onSplit,
    required this.onDelete,
    required this.onMergePrevious,
    required this.onMergeNext,
    required this.onTrimAbove,
    required this.onTrimBelow,
    required this.onInsertAt,
    required this.onBlockChanged,
    super.key,
  });

  final List<EditablePoemBlock> blocks;
  final List<BlockProgressBadge?> badges;
  final List<HiddenImportBlock> hiddenBlocks;
  final bool hiddenExpanded;
  final VoidCallback onToggleHidden;
  final ValueChanged<int> onRestoreHidden;
  final ValueChanged<int> onSplit;
  final ValueChanged<int> onDelete;
  final ValueChanged<int> onMergePrevious;
  final ValueChanged<int> onMergeNext;
  final ValueChanged<int> onTrimAbove;
  final ValueChanged<int> onTrimBelow;
  final ValueChanged<int> onInsertAt;
  final VoidCallback onBlockChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[
          _BlockCard(
            key: ValueKey('import-block-item-${blocks[i].id}'),
            index: i,
            total: blocks.length,
            block: blocks[i],
            badge: i < badges.length ? badges[i] : null,
            onSplit: () => onSplit(i),
            onDelete: () => onDelete(i),
            onMergePrevious: () => onMergePrevious(i),
            onMergeNext: () => onMergeNext(i),
            onTrimAbove: () => onTrimAbove(i),
            onTrimBelow: () => onTrimBelow(i),
            onChanged: onBlockChanged,
          ),
          if (i < blocks.length - 1)
            Center(
              child: IconButton(
                key: ValueKey('import-block-add-between-$i'),
                onPressed: () => onInsertAt(i + 1),
                tooltip: l10n.blockActionInsertHere,
                icon: const Icon(Icons.add_circle_outline, size: 18),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 30),
                padding: EdgeInsets.zero,
              ),
            ),
        ],
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('import-block-add-bottom'),
          onPressed: () => onInsertAt(blocks.length),
          icon: const Icon(Icons.add, size: 18),
          label: Text(l10n.blockActionAdd),
        ),
        if (hiddenBlocks.isNotEmpty) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              key: const ValueKey('import-hidden-blocks-toggle'),
              avatar: Icon(
                hiddenExpanded
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 16,
              ),
              label: Text(
                hiddenExpanded
                    ? l10n.hideHiddenBlocks(hiddenBlocks.length)
                    : l10n.showHiddenBlocks(hiddenBlocks.length),
              ),
              onPressed: onToggleHidden,
            ),
          ),
          if (hiddenExpanded) ...[
            const SizedBox(height: 8),
            for (var i = 0; i < hiddenBlocks.length; i++) ...[
              _HiddenBlockCard(
                index: i,
                hiddenBlock: hiddenBlocks[i],
                onRestore: () => onRestoreHidden(i),
              ),
              if (i < hiddenBlocks.length - 1) const SizedBox(height: 8),
            ],
          ],
        ],
      ],
    );
  }
}

class _BlockCard extends StatelessWidget {
  const _BlockCard({
    required this.index,
    required this.total,
    required this.block,
    required this.badge,
    required this.onSplit,
    required this.onDelete,
    required this.onMergePrevious,
    required this.onMergeNext,
    required this.onTrimAbove,
    required this.onTrimBelow,
    required this.onChanged,
    super.key,
  });

  final int index;
  final int total;
  final EditablePoemBlock block;
  final BlockProgressBadge? badge;
  final VoidCallback onSplit;
  final VoidCallback onDelete;
  final VoidCallback onMergePrevious;
  final VoidCallback onMergeNext;
  final VoidCallback onTrimAbove;
  final VoidCallback onTrimBelow;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasPrev = index > 0;
    final hasNext = index < total - 1;

    return Card(
      key: ValueKey('import-block-card-$index'),
      margin: EdgeInsets.zero,
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        l10n.blockNumber(index + 1),
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (badge != null) _ProgressBadge(badge: badge!),
                    ],
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: block.controller,
                  builder: (context, value, _) {
                    final offset =
                        value.selection.isValid && value.selection.isCollapsed
                        ? value.selection.baseOffset
                        : null;
                    final splittable = canSplitBlock(
                      value.text,
                      cursorOffset: offset,
                    );
                    return IconButton(
                      key: ValueKey('import-block-split-$index'),
                      onPressed: splittable ? onSplit : null,
                      tooltip: l10n.blockActionSplit,
                      icon: const Icon(Icons.horizontal_split, size: 18),
                      visualDensity: VisualDensity.compact,
                    );
                  },
                ),
                IconButton(
                  key: ValueKey('import-block-delete-$index'),
                  onPressed: onDelete,
                  tooltip: l10n.blockActionDelete,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  visualDensity: VisualDensity.compact,
                ),
                if (hasPrev || hasNext)
                  PopupMenuButton<BlockMenuAction>(
                    key: ValueKey('import-block-menu-$index'),
                    tooltip: l10n.moreOptions,
                    icon: const Icon(Icons.more_vert, size: 18),
                    onSelected: (action) {
                      switch (action) {
                        case BlockMenuAction.mergePrevious:
                          onMergePrevious();
                        case BlockMenuAction.mergeNext:
                          onMergeNext();
                        case BlockMenuAction.trimAbove:
                          onTrimAbove();
                        case BlockMenuAction.trimBelow:
                          onTrimBelow();
                      }
                    },
                    itemBuilder: (context) => [
                      if (hasPrev)
                        PopupMenuItem<BlockMenuAction>(
                          value: BlockMenuAction.mergePrevious,
                          child: Text(l10n.blockActionMergePrevious),
                        ),
                      if (hasNext)
                        PopupMenuItem<BlockMenuAction>(
                          value: BlockMenuAction.mergeNext,
                          child: Text(l10n.blockActionMergeNext),
                        ),
                      if (hasPrev)
                        PopupMenuItem<BlockMenuAction>(
                          value: BlockMenuAction.trimAbove,
                          child: Text(l10n.blockActionTrimAbove),
                        ),
                      if (hasNext)
                        PopupMenuItem<BlockMenuAction>(
                          value: BlockMenuAction.trimBelow,
                          child: Text(l10n.blockActionTrimBelow),
                        ),
                    ],
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: TextField(
                key: ValueKey('import-block-input-$index'),
                controller: block.controller,
                minLines: 1,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                style: MnemeTypography.poemStyle(context),
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(vertical: 4),
                ),
                onChanged: (_) => onChanged(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressBadge extends StatelessWidget {
  const _ProgressBadge({required this.badge});

  final BlockProgressBadge badge;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final (label, bg, fg) = switch (badge) {
      BlockProgressBadge.mastered => (
        l10n.blockStatusMastered,
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
      ),
      BlockProgressBadge.mistake => (
        l10n.blockStatusMistake,
        scheme.errorContainer,
        scheme.onErrorContainer,
      ),
      BlockProgressBadge.learning => (
        l10n.blockStatusLearning,
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg),
      ),
    );
  }
}

class _HiddenBlockCard extends StatelessWidget {
  const _HiddenBlockCard({
    required this.index,
    required this.hiddenBlock,
    required this.onRestore,
  });

  final int index;
  final HiddenImportBlock hiddenBlock;
  final VoidCallback onRestore;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final placementLabel = hiddenBlock.placement == HiddenBlockPlacement.top
        ? l10n.hiddenBlockTop
        : l10n.hiddenBlockBottom;

    return Container(
      key: ValueKey('import-hidden-block-$index'),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  placementLabel,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                key: ValueKey('import-hidden-block-restore-$index'),
                onPressed: onRestore,
                icon: const Icon(Icons.restore, size: 16),
                label: Text(l10n.restoreHiddenBlock),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
          Text(
            hiddenBlock.text,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
