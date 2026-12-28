import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/search/models/filter_preset.dart';
import 'package:mneme/l10n/l10n.dart';

/// Horizontal strip of predefined and custom filter preset chips with an
/// optional trailing settings button to manage presets.
class FilterPresetBar extends StatelessWidget {
  const FilterPresetBar({
    required this.presets,
    required this.activePresetId,
    required this.onSelect,
    this.startupPresetId,
    this.onEdit,
    this.onToggleStartup,
    this.onDeleteOrHide,
    this.onManage,
    this.padding = const EdgeInsets.fromLTRB(12, 0, 12, 8),
    super.key,
  });

  final List<PoemFilterPreset> presets;
  final String? activePresetId;
  final String? startupPresetId;
  final ValueChanged<PoemFilterPreset> onSelect;
  final ValueChanged<PoemFilterPreset>? onEdit;
  final ValueChanged<PoemFilterPreset>? onToggleStartup;
  final ValueChanged<PoemFilterPreset>? onDeleteOrHide;
  final VoidCallback? onManage;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hasActions =
        onEdit != null || onToggleStartup != null || onDeleteOrHide != null;
    final resolved = padding.resolve(Directionality.of(context));

    return Padding(
      key: const ValueKey('filter-preset-bar'),
      padding: EdgeInsets.only(top: resolved.top, bottom: resolved.bottom),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
        ),
        child: Padding(
          padding: EdgeInsets.only(left: resolved.left, right: resolved.right),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < presets.length; i++)
                        _PresetTab(
                          key: ValueKey('filter-preset-${presets[i].id}'),
                          preset: presets[i],
                          label: presets[i].resolveLabel(l10n),
                          selected: presets[i].id == activePresetId,
                          isStartup: presets[i].id == startupPresetId,
                          onPressed: () => onSelect(presets[i]),
                          onShowActions: hasActions
                              ? (anchor) => _showPresetMenu(
                                  context,
                                  presets[i],
                                  anchor: anchor,
                                )
                              : null,
                        ),
                    ],
                  ),
                ),
              ),
              if (onManage != null) ...[
                const SizedBox(width: 4),
                IconButton(
                  key: const ValueKey('filter-presets-manage-button'),
                  tooltip: l10n.filterPresetsManage,
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  icon: const Icon(Icons.tune),
                  onPressed: onManage,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showPresetMenu(
    BuildContext context,
    PoemFilterPreset preset, {
    Offset? anchor,
  }) async {
    final l10n = context.l10n;
    final isStartup = preset.id == startupPresetId;
    final isDesktop = MediaQuery.sizeOf(context).width >= 840;

    if (isDesktop && anchor != null) {
      final overlay =
          Overlay.of(context).context.findRenderObject()! as RenderBox;
      final selected = await showMenu<String>(
        context: context,
        position: RelativeRect.fromRect(
          Rect.fromLTWH(anchor.dx, anchor.dy, 0, 0),
          Offset.zero & overlay.size,
        ),
        items: [
          if (onEdit != null)
            PopupMenuItem<String>(
              key: const ValueKey('preset-menu-edit'),
              value: 'edit',
              child: Row(
                children: [
                  const Icon(Icons.edit_outlined, size: 18),
                  const SizedBox(width: 10),
                  Flexible(child: Text(l10n.filterPresetEdit)),
                ],
              ),
            ),
          if (onToggleStartup != null)
            PopupMenuItem<String>(
              key: const ValueKey('preset-menu-startup'),
              value: 'startup',
              child: Row(
                children: [
                  Icon(
                    isStartup ? Icons.star : Icons.star_outline,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      isStartup
                          ? l10n.filterPresetClearStartup
                          : l10n.filterPresetSetStartup,
                    ),
                  ),
                ],
              ),
            ),
          if (onDeleteOrHide != null)
            PopupMenuItem<String>(
              key: const ValueKey('preset-menu-delete-hide'),
              value: 'remove',
              child: Row(
                children: [
                  Icon(
                    preset.isBuiltIn
                        ? Icons.visibility_off_outlined
                        : Icons.delete_outline,
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      preset.isBuiltIn
                          ? l10n.filterPresetHide
                          : l10n.filterPresetDelete,
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
      _dispatchMenuAction(selected, preset);
      return;
    }

    final selected = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Row(
                children: [
                  Icon(filterPresetIconData(preset.iconKey), size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      preset.resolveLabel(l10n),
                      style: Theme.of(sheetContext).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (onEdit != null)
              ListTile(
                key: const ValueKey('preset-menu-edit'),
                leading: const Icon(Icons.edit_outlined),
                title: Text(l10n.filterPresetEdit),
                onTap: () => Navigator.of(sheetContext).pop('edit'),
              ),
            if (onToggleStartup != null)
              ListTile(
                key: const ValueKey('preset-menu-startup'),
                leading: Icon(isStartup ? Icons.star : Icons.star_outline),
                title: Text(
                  isStartup
                      ? l10n.filterPresetClearStartup
                      : l10n.filterPresetSetStartup,
                ),
                onTap: () => Navigator.of(sheetContext).pop('startup'),
              ),
            if (onDeleteOrHide != null)
              ListTile(
                key: const ValueKey('preset-menu-delete-hide'),
                leading: Icon(
                  preset.isBuiltIn
                      ? Icons.visibility_off_outlined
                      : Icons.delete_outline,
                ),
                title: Text(
                  preset.isBuiltIn
                      ? l10n.filterPresetHide
                      : l10n.filterPresetDelete,
                ),
                onTap: () => Navigator.of(sheetContext).pop('remove'),
              ),
          ],
        ),
      ),
    );
    _dispatchMenuAction(selected, preset);
  }

  void _dispatchMenuAction(String? action, PoemFilterPreset preset) {
    switch (action) {
      case 'edit':
        onEdit?.call(preset);
      case 'startup':
        onToggleStartup?.call(preset);
      case 'remove':
        onDeleteOrHide?.call(preset);
      default:
        break;
    }
  }
}

class _PresetTab extends StatelessWidget {
  const _PresetTab({
    required this.preset,
    required this.label,
    required this.selected,
    required this.isStartup,
    required this.onPressed,
    this.onShowActions,
    super.key,
  });

  final PoemFilterPreset preset;
  final String label;
  final bool selected;
  final bool isStartup;
  final VoidCallback onPressed;
  final void Function(Offset? anchor)? onShowActions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = selected ? scheme.primary : scheme.onSurfaceVariant;

    final tab = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
        onTap: onPressed,
        onLongPress: onShowActions == null
            ? null
            : () {
                final box = context.findRenderObject() as RenderBox?;
                final anchor = box?.localToGlobal(Offset(0, box.size.height));
                onShowActions!(anchor);
              },
        child: Semantics(
          selected: selected,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
            constraints: const BoxConstraints(minHeight: 40),
            alignment: Alignment.center,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: selected ? scheme.primary : Colors.transparent,
                  width: 2.5,
                ),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  filterPresetIconData(preset.iconKey),
                  size: 16,
                  color: fg,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: fg,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
                if (isStartup) ...[
                  const SizedBox(width: 4),
                  Icon(Icons.star, size: 12, color: fg),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (onShowActions == null) return tab;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (details) => onShowActions!(details.globalPosition),
      child: tab,
    );
  }
}
