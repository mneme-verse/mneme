import 'package:material_ui/material_ui.dart';
import 'package:mneme/features/search/models/poem_filters.dart';

/// Renders comma-separated [authorNames] as individually tappable links with
/// comfortable hit padding. When [onAuthorTap] is null, renders plain text.
class AuthorLinks extends StatelessWidget {
  const AuthorLinks({
    required this.authorNames,
    this.onAuthorTap,
    this.style,
    this.keyPrefix = 'author-link',
    super.key,
  });

  final String authorNames;
  final ValueChanged<String>? onAuthorTap;
  final TextStyle? style;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final authors = splitAuthorNames(authorNames);
    if (authors.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final baseStyle = style ?? theme.textTheme.bodySmall;

    if (onAuthorTap == null) {
      return Text(
        authors.join(', '),
        style: baseStyle?.copyWith(color: scheme.onSurfaceVariant),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }

    final linkStyle = baseStyle?.copyWith(
      color: scheme.primary,
      fontWeight: FontWeight.w500,
    );

    return Wrap(
      spacing: 4,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (var i = 0; i < authors.length; i++) ...[
          Semantics(
            button: true,
            label: authors[i],
            child: InkWell(
              key: ValueKey(i == 0 ? keyPrefix : '$keyPrefix-$i'),
              borderRadius: BorderRadius.circular(6),
              onTap: () => onAuthorTap!(authors[i]),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                child: Text(
                  authors[i],
                  style: linkStyle,
                ),
              ),
            ),
          ),
          if (i < authors.length - 1)
            Text(
              ',',
              style: baseStyle?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ],
    );
  }
}
