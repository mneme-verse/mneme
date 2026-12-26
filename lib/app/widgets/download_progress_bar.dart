import 'package:material_ui/material_ui.dart';
import 'package:mneme/l10n/l10n.dart';

/// Unified Material 3 download progress indicator used across onboarding,
/// settings, search index prompts, and author offline downloads.
class DownloadProgressBar extends StatelessWidget {
  const DownloadProgressBar({
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.progress,
    this.label,
    this.detailText,
    this.onCancel,
    this.cancelKey,
    this.centered = false,
    this.color,
    super.key,
  });

  /// Bytes downloaded so far when displaying byte-based progress.
  final int receivedBytes;

  /// Total expected bytes when displaying byte-based progress.
  final int totalBytes;

  /// Optional explicit normalized progress (`0.0..1.0`). When omitted,
  /// progress is derived from [receivedBytes] / [totalBytes].
  final double? progress;

  /// Optional status label shown above the bar (or below when no detail text
  /// is available in compact inline mode).
  final String? label;

  /// Optional formatted detail override (e.g. `"3 of 12 poems"`).
  final String? detailText;

  /// Optional cancel callback rendering a compact Cancel button.
  final VoidCallback? onCancel;

  /// Optional key assigned to the Cancel button.
  final Key? cancelKey;

  /// Whether to render the centered onboarding layout instead of the compact
  /// inline row layout.
  final bool centered;

  /// Optional progress bar color override.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final fraction = progress != null
        ? progress!.clamp(0.0, 1.0)
        : (totalBytes > 0 && receivedBytes > 0
              ? (receivedBytes / totalBytes).clamp(0.0, 1.0)
              : null);
    final bytesText =
        detailText ??
        (totalBytes > 0 && receivedBytes > 0
            ? l10n.downloadProgress(
                (receivedBytes / (1024 * 1024)).round(),
                (totalBytes / (1024 * 1024)).round(),
              )
            : null);
    final percentText = fraction != null
        ? '${(fraction * 100).round()}%'
        : null;
    final footerText = bytesText ?? label;
    final showTopLabel = label != null && (centered || bytesText != null);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: centered
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.stretch,
      children: [
        if (showTopLabel) ...[
          Text(
            label!,
            style: centered
                ? theme.textTheme.bodyLarge
                : theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            textAlign: centered ? TextAlign.center : TextAlign.start,
          ),
          SizedBox(height: centered ? 14 : 6),
        ],
        LinearProgressIndicator(
          value: fraction,
          minHeight: 6,
          borderRadius: BorderRadius.circular(4),
          color: color,
        ),
        if (footerText != null || percentText != null || onCancel != null) ...[
          SizedBox(height: centered ? 12 : 6),
          if (centered) ...[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (footerText != null)
                  Flexible(
                    child: Text(
                      footerText,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                if (footerText != null && percentText != null)
                  const SizedBox(width: 8),
                if (percentText != null)
                  Text(
                    percentText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
              ],
            ),
            if (onCancel != null) ...[
              const SizedBox(height: 16),
              TextButton(
                key: cancelKey,
                onPressed: onCancel,
                child: Text(l10n.cancel),
              ),
            ],
          ] else
            Row(
              children: [
                if (footerText != null)
                  Expanded(
                    child: Text(
                      footerText,
                      style: theme.textTheme.bodySmall,
                    ),
                  )
                else
                  const Spacer(),
                if (percentText != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    percentText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                if (onCancel != null) ...[
                  const SizedBox(width: 4),
                  TextButton(
                    key: cancelKey,
                    onPressed: onCancel,
                    child: Text(l10n.cancel),
                  ),
                ],
              ],
            ),
        ],
      ],
    );
  }
}
